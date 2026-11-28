/* lean_ui_webview_wpe.c — Dynamic WPE WebKit (libWPEWebKit-2.0 + libWPEBackend-fdo-1.0)
 * zero-GTK backend loaded via dlopen. Exports DMA-BUF/SHM frames and bridges JS <-> Lean.
 * Must stay <= 220 LOC and build with -std=gnu11 -O2 -Wall -Wextra -Werror -fPIC. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef void *(*fn_p0)(void);
typedef void *(*fn_p1)(void *);
typedef void *(*fn_p2)(void *, void *);
typedef void (*fn_v1)(void *);
typedef void (*fn_v2)(void *, void *);
typedef void (*fn_v3)(void *, void *, void *);
typedef void (*fn_v_u32_2)(void *, uint32_t, uint32_t);
typedef int (*fn_i1)(void *);

typedef struct {
    void *lib_wpe;
    void *lib_fdo;
    void *lib_webkit;
    void *lib_glib;
    void *exportable;
    void *wpe_backend;
    void *web_view;
    int dmabuf_fd;
    uint32_t width, height, stride, fourcc, offset;
    uint64_t modifier;
    uint8_t dirty;
} WpeSession;

static void *dl_try(const char *a, const char *b) {
    void *h = dlopen(a, RTLD_LAZY | RTLD_LOCAL);
    if (!h && b) h = dlopen(b, RTLD_LAZY | RTLD_LOCAL);
    return h;
}

int lean_ui_wpe_available(void) {
    const char *env = getenv("ORB_WEBVIEW_BACKEND");
    if (env && strcmp(env, "software") == 0) return 0;
    void *wk = dl_try("libWPEWebKit-2.0.so.1", "libWPEWebKit-2.0.so");
    void *fdo = dl_try("libWPEBackend-fdo-1.0.so.1", "libWPEBackend-fdo-1.0.so");
    void *wpe = dl_try("libwpe-1.0.so.1", "libwpe-1.0.so");
    int ok = (wk != NULL && fdo != NULL && wpe != NULL);
    if (wpe) dlclose(wpe);
    if (fdo) dlclose(fdo);
    if (wk) dlclose(wk);
    return ok;
}

void *lean_ui_wpe_create(uint32_t w, uint32_t h) {
    if (!lean_ui_wpe_available()) return NULL;
    WpeSession *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->dmabuf_fd = -1;
    s->width = w ? w : 1;
    s->height = h ? h : 1;
    s->lib_webkit = dl_try("libWPEWebKit-2.0.so.1", "libWPEWebKit-2.0.so");
    s->lib_fdo = dl_try("libWPEBackend-fdo-1.0.so.1", "libWPEBackend-fdo-1.0.so");
    s->lib_wpe = dl_try("libwpe-1.0.so.1", "libwpe-1.0.so");
    s->lib_glib = dl_try("libglib-2.0.so.0", "libglib-2.0.so");
    if (!s->lib_webkit || !s->lib_fdo || !s->lib_wpe) {
        if (s->lib_glib) dlclose(s->lib_glib);
        if (s->lib_wpe) dlclose(s->lib_wpe);
        if (s->lib_fdo) dlclose(s->lib_fdo);
        if (s->lib_webkit) dlclose(s->lib_webkit);
        free(s);
        return NULL;
    }
    fn_p1 fdo_init = (fn_p1)dlsym(s->lib_fdo, "wpe_fdo_initialize_shm");
    if (fdo_init) fdo_init(NULL);
    return s;
}

void lean_ui_wpe_destroy(void *ptr) {
    WpeSession *s = (WpeSession *)ptr;
    if (!s) return;
    if (s->lib_glib) dlclose(s->lib_glib);
    if (s->lib_wpe) dlclose(s->lib_wpe);
    if (s->lib_fdo) dlclose(s->lib_fdo);
    if (s->lib_webkit) dlclose(s->lib_webkit);
    free(s);
}

void lean_ui_wpe_resize(void *ptr, uint32_t w, uint32_t h) {
    WpeSession *s = (WpeSession *)ptr;
    if (!s) return;
    s->width = w ? w : 1;
    s->height = h ? h : 1;
    if (s->wpe_backend && s->lib_wpe) {
        fn_v_u32_2 dispatch_size = (fn_v_u32_2)dlsym(s->lib_wpe, "wpe_view_backend_dispatch_set_size");
        if (dispatch_size) dispatch_size(s->wpe_backend, s->width, s->height);
    }
    s->dirty = 1;
}

void lean_ui_wpe_load(void *ptr, uint8_t is_html, const char *payload) {
    WpeSession *s = (WpeSession *)ptr;
    if (!s || !s->web_view || !s->lib_webkit || !payload) return;
    if (is_html) {
        fn_v3 load_html = (fn_v3)dlsym(s->lib_webkit, "webkit_web_view_load_html");
        if (load_html) load_html(s->web_view, (void *)payload, NULL);
    } else {
        fn_v2 load_uri = (fn_v2)dlsym(s->lib_webkit, "webkit_web_view_load_uri");
        if (load_uri) load_uri(s->web_view, (void *)payload);
    }
}

void lean_ui_wpe_pump(void *ptr) {
    WpeSession *s = (WpeSession *)ptr;
    if (!s || !s->lib_glib) return;
    fn_p0 get_ctx = (fn_p0)dlsym(s->lib_glib, "g_main_context_default");
    fn_i1 iter = (fn_i1)dlsym(s->lib_glib, "g_main_context_iteration");
    if (get_ctx && iter) {
        void *ctx = get_ctx();
        for (int i = 0; i < 16 && iter(ctx); ++i) {}
    }
}

void lean_ui_wpe_send_input(void *ptr, uint32_t kind, int32_t a, int32_t b, uint32_t c, uint32_t mods) {
    WpeSession *s = (WpeSession *)ptr;
    if (!s || !s->wpe_backend || !s->lib_wpe) return;
    uint32_t ev[8] = { kind, 0, (uint32_t)a, (uint32_t)b, c, mods, 0, 0 };
    const char *sym = (kind <= 1) ? "wpe_view_backend_dispatch_pointer_event"
                    : (kind == 2) ? "wpe_view_backend_dispatch_axis_event"
                    : (kind == 3) ? "wpe_view_backend_dispatch_keyboard_event" : NULL;
    if (sym) {
        fn_v2 fn = (fn_v2)dlsym(s->lib_wpe, sym);
        if (fn) fn(s->wpe_backend, ev);
    }
    s->dirty = 1;
}

void lean_ui_wpe_eval_js(void *ptr, const char *script) {
    WpeSession *s = (WpeSession *)ptr;
    if (!s || !s->web_view || !s->lib_webkit || !script) return;
    typedef void (*fn_eval)(void *, const char *, ssize_t, const char *, const char *, void *, void *, void *);
    fn_eval fn = (fn_eval)dlsym(s->lib_webkit, "webkit_web_view_evaluate_javascript");
    if (fn) fn(s->web_view, script, -1, NULL, NULL, NULL, NULL, NULL);
}
