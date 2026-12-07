/* lean_ui_webview.c — C11 leaf shim for LeanUI.WebView: WPE WebKit in orb-webview-host
 * (lean_ui_webview_ipc.c) when it is installed, else a deterministic software stand-in.
 * Must stay <= 220 LOC and build with -std=gnu11 -O2 -Wall -Wextra -Werror -fPIC. */
#define _GNU_SOURCE
#include "lean_ui.h"
#include "lean_ui_webview_ipc.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint32_t w, h, scale120;
    uint8_t dirty;
    LeanUiWvHost *host; /* NULL: software stand-in */
    uint8_t *rgba;
    size_t rgba_cap;
    char *url;
    char *inbox;
    size_t inbox_len, inbox_cap;
} LeanUiWebView;

static void wv_append_inbox(LeanUiWebView *v, const char *s) {
    size_t n = strlen(s), need = v->inbox_len + n + 2;
    if (n == 0) return;
    if (need > v->inbox_cap) {
        char *p = realloc(v->inbox, need * 2);
        if (!p) return;
        v->inbox = p, v->inbox_cap = need * 2;
    }
    if (v->inbox_len > 0) v->inbox[v->inbox_len++] = '\n';
    memcpy(v->inbox + v->inbox_len, s, n);
    v->inbox[v->inbox_len += n] = '\0';
}

static void wv_render_sw(LeanUiWebView *v) {
    size_t need = (size_t)v->w * (size_t)v->h * 4;
    if (need == 0) return;
    if (need > v->rgba_cap) {
        uint8_t *p = realloc(v->rgba, need);
        if (!p) return;
        v->rgba = p, v->rgba_cap = need;
    }
    uint32_t hash = 2166136261u; /* FNV-1a of the URL picks the colour */
    for (const unsigned char *c = (const unsigned char *)(v->url ? v->url : ""); *c; ++c) hash = (hash ^ *c) * 16777619u;
    const uint8_t px[4] = {(uint8_t)(24 + (hash & 0x1f)), (uint8_t)(26 + ((hash >> 5) & 0x1f)),
                           (uint8_t)(32 + ((hash >> 10) & 0x1f)), 255};
    for (size_t i = 0; i < need; i += 4) memcpy(v->rgba + i, px, 4);
    v->dirty = 1;
}

static void put_u32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static void on_page_msg(void *ctx, const char *msg, size_t n) {
    char *s = strndup(msg, n);
    if (s) wv_append_inbox((LeanUiWebView *)ctx, s);
    free(s);
}

lean_obj_res lean_ui_wv_backend_info(lean_obj_arg w) {
    (void)w;
    return lean_io_result_mk_ok(lean_mk_string(lean_ui_wvh_path() ? "wpe-shm" : "software"));
}

/* The host connection's socket, which the window loop polls; 0xffffffff without a host. */
lean_obj_res lean_ui_wv_fd(size_t handle, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    return lean_io_result_mk_ok(lean_box_uint32(v && v->host && v->host->sock >= 0 ? (uint32_t)v->host->sock : 0xffffffffu));
}

lean_obj_res lean_ui_wv_create(uint32_t width, uint32_t height, uint32_t scale120, uint32_t caps, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = calloc(1, sizeof(*v));
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("oom")));
    v->w = width ? width : 1;
    v->h = height ? height : 1;
    v->scale120 = scale120 ? scale120 : 120;
    v->host = lean_ui_wvh_spawn(v->w, v->h, v->scale120, caps);
    if (!v->host) wv_render_sw(v);
    return lean_io_result_mk_ok(lean_box_usize((size_t)(uintptr_t)v));
}

lean_obj_res lean_ui_wv_destroy(size_t handle, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (v) {
        lean_ui_wvh_close(v->host);
        free(v->rgba);
        free(v->url);
        free(v->inbox);
        free(v);
    }
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_wv_resize(size_t handle, uint32_t width, uint32_t height, uint32_t scale120,
                               lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    v->w = width ? width : 1;
    v->h = height ? height : 1;
    v->scale120 = scale120 ? scale120 : 120;
    uint32_t msg[3] = {v->w, v->h, v->scale120};
    if (v->host) lean_ui_wvh_send(v->host, ORB_WV_RESIZE, msg, sizeof msg, NULL, 0);
    else wv_render_sw(v);
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_wv_load(size_t handle, uint8_t is_html, b_lean_obj_arg payload, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    const char *s = lean_string_cstr(payload);
    if (v->host) {
        lean_ui_wvh_send(v->host, is_html ? ORB_WV_LOAD_HTML : ORB_WV_LOAD_URI, s, strlen(s), NULL, 0);
        return lean_io_result_mk_ok(lean_box(0));
    }
    free(v->url);
    v->url = strdup(lean_string_cstr(payload));
    wv_render_sw(v);
    return lean_io_result_mk_ok(lean_box(0));
}
lean_obj_res lean_ui_wv_eval_js(size_t handle, uint8_t wait_reply, b_lean_obj_arg script, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    const char *s = lean_string_cstr(script);
    if (v->host && !wait_reply) {
        uint32_t id = 0;
        lean_ui_wvh_send(v->host, ORB_WV_EVAL_JS, &id, 4, s, strlen(s));
        return lean_io_result_mk_ok(lean_mk_string("ok"));
    }
    if (v->host) {
        int ok = 0;
        char *r = lean_ui_wvh_eval(v->host, s, 10000, &ok, on_page_msg, v);
        lean_obj_res out = r && ok ? lean_io_result_mk_ok(lean_mk_string(r))
                                   : lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string(r ? r : "webview eval timed out")));
        free(r);
        return out;
    }
    if (strncmp(s, "window.__orbPost(", 17) == 0) wv_append_inbox(v, s + 17);
    return lean_io_result_mk_ok(lean_mk_string("ok"));
}
lean_obj_res lean_ui_wv_post_message(size_t handle, b_lean_obj_arg msg, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    const char *s = lean_string_cstr(msg);
    if (v->host) lean_ui_wvh_send(v->host, ORB_WV_POST_MESSAGE, s, strlen(s), NULL, 0);
    else if (strncmp(s, "echo:", 5) == 0) wv_append_inbox(v, s + 5);
    return lean_io_result_mk_ok(lean_box(0));
}
lean_obj_res lean_ui_wv_poll_messages(size_t handle, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    lean_ui_wvh_pump(v->host, 0, on_page_msg, v);
    lean_obj_res out = lean_mk_string(v->inbox_len ? v->inbox : "");
    v->inbox_len = 0;
    if (v->inbox) v->inbox[0] = '\0';
    return lean_io_result_mk_ok(out);
}
lean_obj_res lean_ui_wv_send_input(size_t handle, uint32_t kind, int32_t a, int32_t b, uint32_t c,
                                   uint32_t mods, b_lean_obj_arg text, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    uint32_t ev[5] = {kind, (uint32_t)a, (uint32_t)b, c, mods}; /* then the IME kinds' text */
    if (v->host) lean_ui_wvh_send(v->host, ORB_WV_INPUT, ev, sizeof ev, lean_string_cstr(text), lean_string_size(text) - 1);
    else v->dirty = 1;
    return lean_io_result_mk_ok(lean_box(0));
}
lean_obj_res lean_ui_wv_release_frame(size_t handle, uint32_t id, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (v && v->host) lean_ui_wvh_release_id(v->host, id);
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_wv_acquire_frame(size_t handle, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    LeanUiWvFrame f;
    if (v->host) {
        lean_ui_wvh_pump(v->host, 0, on_page_msg, v);
        if (lean_ui_wvh_take_dmabuf(v->host, &f)) {
            /* kind 2: id w h fourcc modifier(u64) n, then (fd offset stride) per plane; fds stay
             * valid until lean_ui_wv_release_frame(id). */
            size_t len = 29 + 12 * (size_t)f.nfds;
            lean_obj_res ba = lean_alloc_sarray(1, len, len);
            uint8_t *d = lean_sarray_cptr(ba);
            d[0] = 2;
            put_u32(d + 1, f.dmabuf.id); put_u32(d + 5, f.dmabuf.width); put_u32(d + 9, f.dmabuf.height);
            put_u32(d + 13, f.dmabuf.fourcc); put_u32(d + 17, f.dmabuf.modifier_lo); put_u32(d + 21, f.dmabuf.modifier_hi);
            put_u32(d + 25, (uint32_t)f.nfds);
            for (int i = 0; i < f.nfds; i++) {
                put_u32(d + 29 + 12 * i, (uint32_t)f.fds[i]);
                put_u32(d + 33 + 12 * i, f.dmabuf.offsets[i]);
                put_u32(d + 37 + 12 * i, f.dmabuf.strides[i]);
            }
            return lean_io_result_mk_ok(ba);
        }
        if (lean_ui_wvh_take_frame(v->host, &v->rgba, &v->rgba_cap, &v->w, &v->h)) v->dirty = 1;
    }
    if (!v->dirty) { /* kind 0: no new frame */
        lean_obj_res ba = lean_alloc_sarray(1, 1, 1);
        return lean_sarray_cptr(ba)[0] = 0, lean_io_result_mk_ok(ba);
    }
    v->dirty = 0;
    size_t px = (size_t)v->w * (size_t)v->h * 4;
    lean_obj_res ba = lean_alloc_sarray(1, 17 + px, 17 + px);
    uint8_t *d = lean_sarray_cptr(ba);
    d[0] = 1;
    put_u32(d + 1, v->w); put_u32(d + 5, v->h);
    put_u32(d + 9, v->w * 4); put_u32(d + 13, (uint32_t)px);
    if (v->rgba && px <= v->rgba_cap) memcpy(d + 17, v->rgba, px);
    return lean_io_result_mk_ok(ba);
}
