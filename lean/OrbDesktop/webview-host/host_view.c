/* The web view: a WPEPlatform headless display whose views hand every rendered buffer to LeanUI
 * as a memfd frame instead of dropping it. WebKit renders the next frame only once LeanUI sends
 * ORB_WV_FRAME_DONE for the previous one, which keeps the two processes in step. */
#define _GNU_SOURCE
#include "host.h"
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wpe/headless/wpe-headless.h>

static void send_u32(uint32_t type, uint32_t v) { orb_host_send(type, &v, 4, NULL, 0, -1); }

/* Copies the buffer's premultiplied BGRA pixels into a sealed memfd and sends it. */
static gboolean export_frame(WPEBuffer *buffer, GError **error) {
    int w = wpe_buffer_get_width(buffer), h = wpe_buffer_get_height(buffer);
    GBytes *px;
    uint32_t stride;
    if (WPE_IS_BUFFER_SHM(buffer)) {
        px = wpe_buffer_shm_get_data(WPE_BUFFER_SHM(buffer));
        stride = wpe_buffer_shm_get_stride(WPE_BUFFER_SHM(buffer));
    } else {
        if (!(px = wpe_buffer_import_to_pixels(buffer, error))) return FALSE;
        stride = (uint32_t)w * 4; /* rows come back unpadded */
    }
    gsize size = 0;
    const void *data = g_bytes_get_data(px, &size);
    if (w <= 0 || h <= 0 || size < (gsize)stride * (gsize)h) {
        g_set_error_literal(error, WPE_VIEW_ERROR, WPE_VIEW_ERROR_RENDER_FAILED, "short frame");
        return FALSE;
    }
    size = (gsize)stride * (gsize)h;
    int fd = memfd_create("orb-webview-frame", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    void *map = MAP_FAILED;
    if (fd >= 0 && ftruncate(fd, (off_t)size) == 0) map = mmap(NULL, size, PROT_WRITE, MAP_SHARED, fd, 0);
    if (map == MAP_FAILED) {
        if (fd >= 0) close(fd);
        g_set_error_literal(error, WPE_VIEW_ERROR, WPE_VIEW_ERROR_RENDER_FAILED, "memfd");
        return FALSE;
    }
    memcpy(map, data, size);
    munmap(map, size);
    fcntl(fd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SEAL);
    OrbWvFrame f = {++orb_host.next_id, (uint32_t)w, (uint32_t)h, stride, ORB_WV_FOURCC_ARGB8888};
    int rc = orb_host_send(ORB_WV_FRAME, &f, sizeof f, NULL, 0, fd);
    close(fd);
    if (rc) {
        g_set_error_literal(error, WPE_VIEW_ERROR, WPE_VIEW_ERROR_RENDER_FAILED, "send");
        return FALSE;
    }
    orb_host.shown_id = f.id;
    return TRUE;
}

/* Replaces WPEViewHeadless::render_buffer (the class vtable is public ABI). */
static gboolean render_buffer(WPEView *view, WPEBuffer *buffer, const WPERectangle *damage, guint n_damage,
                              GError **error) {
    (void)view; (void)damage; (void)n_damage;
    if (!export_frame(buffer, error)) return FALSE;
    g_set_object(&orb_host.shown, buffer);
    return TRUE;
}

void orb_view_frame_done(uint32_t id) {
    if (!orb_host.shown || id != orb_host.shown_id) return;
    WPEBuffer *b = orb_host.shown;
    orb_host.shown = NULL;
    /* The pixels were copied, so the buffer is free as soon as LeanUI has the frame. */
    wpe_view_buffer_rendered(orb_host.view, b);
    wpe_view_buffer_released(orb_host.view, b);
    g_object_unref(b);
}

static void on_message(WebKitUserContentManager *m, JSCValue *value, gpointer data) {
    (void)m; (void)data;
    char *s = jsc_value_is_string(value) ? jsc_value_to_string(value) : jsc_value_to_json(value, 0);
    if (s) orb_host_send(ORB_WV_MESSAGE, s, strlen(s), NULL, 0, -1);
    g_free(s);
}

static void on_eval(GObject *src, GAsyncResult *res, gpointer data) {
    uint32_t head[2] = {GPOINTER_TO_UINT(data), 1};
    GError *err = NULL;
    JSCValue *v = webkit_web_view_evaluate_javascript_finish(WEBKIT_WEB_VIEW(src), res, &err);
    char *s = NULL;
    if (!v) head[1] = 0, s = g_strdup(err ? err->message : "error");
    else if (jsc_value_is_undefined(v) || jsc_value_is_null(v)) s = g_strdup("");
    else s = jsc_value_is_string(v) ? jsc_value_to_string(v) : jsc_value_to_json(v, 0);
    orb_host_send(ORB_WV_EVAL_RESULT, head, sizeof head, s ? s : "", s ? strlen(s) : 0, -1);
    g_free(s);
    g_clear_error(&err);
    g_clear_object(&v);
}

void orb_view_eval(uint32_t id, const char *script) {
    webkit_web_view_evaluate_javascript(orb_host.web, script, -1, NULL, NULL, NULL, on_eval, GUINT_TO_POINTER(id));
}

void orb_view_post(const char *message) {
    GVariantDict args;
    g_variant_dict_init(&args, NULL);
    g_variant_dict_insert(&args, "m", "s", message);
    webkit_web_view_call_async_javascript_function(orb_host.web, "window.__orbReceive && window.__orbReceive(m)", -1,
                                                   g_variant_dict_end(&args), NULL, NULL, NULL, NULL, NULL);
}

static void on_load(WebKitWebView *web, WebKitLoadEvent ev, gpointer data) {
    (void)web; (void)data;
    send_u32(ORB_WV_LOAD_STATE, (uint32_t)ev);
}

static void on_crash(WebKitWebView *web, WebKitWebProcessTerminationReason reason, gpointer data) {
    (void)data;
    send_u32(ORB_WV_CRASHED, (uint32_t)reason);
    g_clear_object(&orb_host.shown);
    webkit_web_view_reload(web);
}

void orb_view_resize(uint32_t width, uint32_t height, uint32_t scale120) {
    WPEToplevel *top = wpe_view_get_toplevel(orb_host.view);
    orb_host.scale = (scale120 ? scale120 : 120) / 120.0;
    if (!top) return;
    wpe_toplevel_scale_changed(top, orb_host.scale);
    /* LeanUI sizes are buffer pixels; WPE sizes are logical. */
    wpe_toplevel_resize(top, (int)(width / orb_host.scale + 0.5), (int)(height / orb_host.scale + 0.5));
}

static guint wpe_button(uint32_t b) {
    switch (b) {
    case 0x110: return WPE_BUTTON_PRIMARY; /* evdev BTN_LEFT */
    case 0x111: return WPE_BUTTON_SECONDARY;
    case 0x112: return WPE_BUTTON_MIDDLE;
    default: return b ? b : WPE_BUTTON_PRIMARY;
    }
}

void orb_view_input(uint32_t kind, int32_t a, int32_t b, uint32_t c, uint32_t mods) {
    WPEView *v = orb_host.view;
    guint32 t = (guint32)(g_get_monotonic_time() / 1000);
    WPEModifiers m = (WPEModifiers)(mods & 0x1f);
    double x = a / orb_host.scale, y = b / orb_host.scale;
    WPEEvent *e = NULL;
    switch (kind) {
    case ORB_WV_IN_MOVE:
        e = wpe_event_pointer_move_new(WPE_EVENT_POINTER_MOVE, v, WPE_INPUT_SOURCE_MOUSE, t, m, x, y, 0, 0);
        break;
    case ORB_WV_IN_BUTTON: {
        guint btn = wpe_button(c & 0xffff), count = 0; /* WPE wants 0 on release */
        gboolean down = (c & 0x10000) != 0;
        if (down) count = wpe_view_compute_press_count(v, x, y, btn, t);
        e = wpe_event_pointer_button_new(down ? WPE_EVENT_POINTER_DOWN : WPE_EVENT_POINTER_UP, v,
                                         WPE_INPUT_SOURCE_MOUSE, t, m, btn, x, y, count);
        break;
    }
    case ORB_WV_IN_SCROLL:
        e = wpe_event_scroll_new(v, WPE_INPUT_SOURCE_MOUSE, t, m, a / orb_host.scale, b / orb_host.scale, TRUE, FALSE, 0, 0);
        break;
    case ORB_WV_IN_KEY: {
        guint keycode = (guint)a + 8, keyval = 0; /* evdev -> xkb keycode */
        WPEKeymap *km = wpe_display_get_keymap(wpe_view_get_display(v));
        wpe_keymap_translate_keyboard_state(km, keycode, m, 0, &keyval, NULL, NULL, NULL);
        e = wpe_event_keyboard_new(b ? WPE_EVENT_KEYBOARD_KEY_DOWN : WPE_EVENT_KEYBOARD_KEY_UP, v,
                                   WPE_INPUT_SOURCE_KEYBOARD, t, m, keycode, keyval);
        break;
    }
    case ORB_WV_IN_FOCUS:
        if (a) wpe_view_focus_in(v);
        else wpe_view_focus_out(v);
        return;
    default:
        return;
    }
    wpe_view_event(v, e);
    wpe_event_unref(e);
}

int orb_view_start(uint32_t width, uint32_t height, uint32_t scale120) {
    WPEViewClass *klass = g_type_class_ref(WPE_TYPE_VIEW_HEADLESS);
    klass->render_buffer = render_buffer;
    WPEDisplay *display = wpe_display_headless_new();
    WebKitUserContentManager *ucm = webkit_user_content_manager_new();
    /* Same channel name as the GTK shell, so orb/src runs unchanged. */
    g_signal_connect(ucm, "script-message-received::orbNative", G_CALLBACK(on_message), NULL);
    webkit_user_content_manager_register_script_message_handler(ucm, "orbNative", NULL);
    orb_host.web = WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "display", display, "user-content-manager", ucm, NULL));
    g_object_unref(ucm);
    g_object_unref(display);
    orb_host.view = webkit_web_view_get_wpe_view(orb_host.web);
    if (!orb_host.view) return 1;
    g_signal_connect(orb_host.web, "load-changed", G_CALLBACK(on_load), NULL);
    g_signal_connect(orb_host.web, "web-process-terminated", G_CALLBACK(on_crash), NULL);
    orb_view_resize(width, height, scale120);
    return 0;
}
