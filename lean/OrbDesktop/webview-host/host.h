/* orb-webview-host internals. The host is a separate process linked against the pinned WPE
 * WebKit (nix/wpewebkit); LeanUI talks to it over lean_ui_webview_proto.h. */
#ifndef ORB_WEBVIEW_HOST_H
#define ORB_WEBVIEW_HOST_H
#include "lean_ui_webview_proto.h"
#include <stddef.h>
#include <wpe/webkit.h>

typedef struct {
    int sock;              /* SOCK_SEQPACKET end shared with LeanUI */
    GMainLoop *loop;
    WebKitWebView *web;
    WPEView *view;
    /* Frames sent to LeanUI and not yet released (FRAME_DONE). `shown` once LeanUI took one
     * (FRAME_SHOWN); `rendered` once WebKit was told it may draw the next frame, which waits for a
     * free slot: LeanUI never holds more than ORB_WV_MAX_HELD frames and none is taken back. */
    struct { WPEBuffer *buffer; uint32_t id; int shown, rendered; } held[ORB_WV_MAX_HELD];
    uint32_t shown_id, next_id;
    double scale;          /* Wayland logical-to-buffer scale (scale120 / 120.0) */
    double wpe_scale;      /* Integer WPEToplevel scale (1.0 on fractional displays) */
    double user_zoom;      /* User Ctrl+=/Ctrl+-/Ctrl+0 multiplier (default 1.0) */
    int dmabuf_ok;         /* LeanUI announced ORB_WV_CAP_DMABUF */
    int focused;           /* Latest ORB_WV_IN_FOCUS state, re-applied across page navigations */
} OrbHost;

extern OrbHost orb_host;

/* host_main.c */
/* Sends one message with `nfds` fds (0..ORB_WV_MAX_PLANES) in SCM_RIGHTS. */
int orb_host_send(uint32_t type, const void *a, size_t alen, const void *b, size_t blen, const int *fds, int nfds);

/* host_view.c */
int orb_view_start(uint32_t width, uint32_t height, uint32_t scale120);
void orb_view_resize(uint32_t width, uint32_t height, uint32_t scale120);
void orb_view_apply_zoom(void);
void orb_view_frame_shown(uint32_t id);
void orb_view_frame_done(uint32_t id);
void orb_view_eval(uint32_t id, const char *script);
void orb_view_post(const char *message);

/* host_shell.c: the GTK shell's web setup (ORB_UI_ROOT); NULL / -1 outside shell mode */
int orb_shell_context(WebKitWebContext **ctx);
int orb_shell_configure(WebKitWebView *web, WebKitUserContentManager *ucm);

/* host_locald.c: orb-locald for shell mode (ORB_LOCALD_BIN without ORB_LOCALD_PORT) */
int orb_locald_start(void);
void orb_locald_stop(void);

/* host_input.c */
enum {
    ORB_WV_SCROLL_SUBPX  = 1, /* ORB_WV_IN_SCROLL c flag: a, b are 1/64 logical px (else device px) */
    ORB_WV_SCROLL_FINGER = 2, /* touchpad / continuous source (eligible for kinetic inertia) */
    ORB_WV_SCROLL_STOP   = 4  /* wl_pointer.axis_stop: fingers lifted, engage coast immediately */
};
void orb_view_input(uint32_t kind, int32_t a, int32_t b, uint32_t c, uint32_t mods, const char *text, size_t len);
void orb_input_release_secondary(void);

/* host_ime.c: text-input-v3 batches from LeanUI as the web view's input method context */
void orb_ime_attach(WebKitWebView *web);
void orb_ime_input(uint32_t kind, uint32_t a, uint32_t b, const char *text, size_t len);

/* host_clipboard.c: Wayland clipboard bridge (wl-copy / wl-paste) */
void orb_clipboard_init(WPEDisplay *display);
void orb_clipboard_sync(void);

/* host_theme.c: system dark-mode sync (XDG Desktop Portal -> WPE_SETTING_DARK_MODE) */
void orb_theme_init(WPEDisplay *display);

#endif
