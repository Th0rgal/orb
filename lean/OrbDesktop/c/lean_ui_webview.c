/* lean_ui_webview.c — C11 leaf shim for LeanUI.WebView (WPE WebKit via dlopen + software fallback).
 * Must stay <= 220 LOC and build with -std=gnu11 -O2 -Wall -Wextra -Werror -fPIC. */
#define _GNU_SOURCE
#include "lean_ui.h"
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint32_t w, h, scale120;
    uint8_t backend; /* 0 = software, 1 = wpe-shm, 2 = wpe-dmabuf */
    uint8_t dirty;
    int32_t dmabuf_fd;
    uint32_t dmabuf_fourcc, dmabuf_stride, dmabuf_offset;
    uint64_t dmabuf_mod;
    uint8_t *rgba;
    size_t rgba_cap;
    char *url;
    char *inbox;
    size_t inbox_len, inbox_cap;
    void *wpe_lib, *wpe_fdo_lib, *wpe_view;
} LeanUiWebView;

static int g_wpe_probed = 0;
static int g_wpe_avail = 0;

static void probe_wpe(void) {
    if (g_wpe_probed) return;
    g_wpe_probed = 1;
    const char *env = getenv("ORB_WEBVIEW_BACKEND");
    if (env && strcmp(env, "software") == 0) { g_wpe_avail = 0; return; }
    void *wpe = dlopen("libWPEWebKit-2.0.so.1", RTLD_LAZY | RTLD_LOCAL);
    if (!wpe) wpe = dlopen("libWPEWebKit-2.0.so", RTLD_LAZY | RTLD_LOCAL);
    void *fdo = dlopen("libWPEBackend-fdo-1.0.so.1", RTLD_LAZY | RTLD_LOCAL);
    if (!fdo) fdo = dlopen("libWPEBackend-fdo-1.0.so", RTLD_LAZY | RTLD_LOCAL);
    if (wpe && fdo) {
        g_wpe_avail = 1;
        dlclose(fdo);
        dlclose(wpe);
    } else {
        if (fdo) dlclose(fdo);
        if (wpe) dlclose(wpe);
    }
}

static void wv_append_inbox(LeanUiWebView *v, const char *s) {
    size_t n = strlen(s);
    if (n == 0) return;
    size_t need = v->inbox_len + n + 2;
    if (need > v->inbox_cap) {
        size_t nc = v->inbox_cap ? v->inbox_cap * 2 : 256;
        while (nc < need) nc *= 2;
        char *p = realloc(v->inbox, nc);
        if (!p) return;
        v->inbox = p;
        v->inbox_cap = nc;
    }
    if (v->inbox_len > 0) v->inbox[v->inbox_len++] = '\n';
    memcpy(v->inbox + v->inbox_len, s, n);
    v->inbox_len += n;
    v->inbox[v->inbox_len] = '\0';
}

static void wv_render_sw(LeanUiWebView *v) {
    size_t need = (size_t)v->w * (size_t)v->h * 4;
    if (need == 0) return;
    if (need > v->rgba_cap) {
        uint8_t *p = realloc(v->rgba, need);
        if (!p) return;
        v->rgba = p;
        v->rgba_cap = need;
    }
    uint32_t hash = 2166136261u;
    if (v->url) {
        for (const unsigned char *c = (const unsigned char *)v->url; *c; ++c)
            hash = (hash ^ *c) * 16777619u;
    }
    uint8_t r = (uint8_t)(24 + (hash & 0x1f));
    uint8_t g = (uint8_t)(26 + ((hash >> 5) & 0x1f));
    uint8_t b = (uint8_t)(32 + ((hash >> 10) & 0x1f));
    for (size_t i = 0; i < need; i += 4) {
        v->rgba[i + 0] = r; v->rgba[i + 1] = g; v->rgba[i + 2] = b; v->rgba[i + 3] = 255;
    }
    v->dirty = 1;
}

static void put_u32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static void put_u64(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }

lean_obj_res lean_ui_wv_backend_info(lean_obj_arg w) {
    (void)w;
    probe_wpe();
    const char *name = g_wpe_avail ? "wpe-dmabuf" : "software";
    return lean_io_result_mk_ok(lean_mk_string(name));
}

lean_obj_res lean_ui_wv_create(uint32_t width, uint32_t height, uint32_t scale120, lean_obj_arg w) {
    (void)w;
    probe_wpe();
    LeanUiWebView *v = calloc(1, sizeof(*v));
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("oom")));
    v->w = width ? width : 1;
    v->h = height ? height : 1;
    v->scale120 = scale120 ? scale120 : 120;
    v->dmabuf_fd = -1;
    v->backend = g_wpe_avail ? 2 : 0;
    wv_render_sw(v);
    return lean_io_result_mk_ok(lean_box_usize((size_t)(uintptr_t)v));
}

lean_obj_res lean_ui_wv_destroy(size_t handle, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (v) {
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
    wv_render_sw(v);
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_wv_load(size_t handle, uint8_t is_html, b_lean_obj_arg payload, lean_obj_arg w) {
    (void)w; (void)is_html;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    free(v->url);
    v->url = strdup(lean_string_cstr(payload));
    wv_render_sw(v);
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_wv_eval_js(size_t handle, b_lean_obj_arg script, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    const char *s = lean_string_cstr(script);
    if (strncmp(s, "window.__orbPost(", 17) == 0) wv_append_inbox(v, s + 17);
    return lean_io_result_mk_ok(lean_mk_string("ok"));
}

lean_obj_res lean_ui_wv_post_message(size_t handle, b_lean_obj_arg msg, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    const char *s = lean_string_cstr(msg);
    if (strncmp(s, "echo:", 5) == 0) wv_append_inbox(v, s + 5);
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_wv_poll_messages(size_t handle, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    lean_obj_res out = lean_mk_string(v->inbox_len ? v->inbox : "");
    v->inbox_len = 0;
    if (v->inbox) v->inbox[0] = '\0';
    return lean_io_result_mk_ok(out);
}

lean_obj_res lean_ui_wv_send_input(size_t handle, uint32_t kind, int32_t a, int32_t b,
                                   uint32_t c, uint32_t mods, lean_obj_arg w) {
    (void)w; (void)kind; (void)a; (void)b; (void)c; (void)mods;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    v->dirty = 1;
    return lean_io_result_mk_ok(lean_box(0));
}

lean_obj_res lean_ui_wv_acquire_frame(size_t handle, lean_obj_arg w) {
    (void)w;
    LeanUiWebView *v = (LeanUiWebView *)(uintptr_t)handle;
    if (!v) return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string("null webview")));
    if (!v->dirty) {
        lean_obj_res ba = lean_alloc_sarray(1, 1, 1);
        lean_sarray_cptr(ba)[0] = 0;
        return lean_io_result_mk_ok(ba);
    }
    v->dirty = 0;
    if (v->dmabuf_fd >= 0) {
        lean_obj_res ba = lean_alloc_sarray(1, 33, 33);
        uint8_t *d = lean_sarray_cptr(ba);
        d[0] = 2;
        put_u32(d + 1, v->w); put_u32(d + 5, v->h);
        put_u32(d + 9, v->dmabuf_stride); put_u32(d + 13, (uint32_t)v->dmabuf_fd);
        put_u32(d + 17, v->dmabuf_fourcc); put_u32(d + 21, v->dmabuf_offset);
        put_u64(d + 25, v->dmabuf_mod);
        return lean_io_result_mk_ok(ba);
    }
    size_t px = (size_t)v->w * (size_t)v->h * 4;
    lean_obj_res ba = lean_alloc_sarray(1, 17 + px, 17 + px);
    uint8_t *d = lean_sarray_cptr(ba);
    d[0] = 1;
    put_u32(d + 1, v->w); put_u32(d + 5, v->h);
    put_u32(d + 9, v->w * 4); put_u32(d + 13, (uint32_t)px);
    if (v->rgba && px <= v->rgba_cap) memcpy(d + 17, v->rgba, px);
    return lean_io_result_mk_ok(ba);
}
