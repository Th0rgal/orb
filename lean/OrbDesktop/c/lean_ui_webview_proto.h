/* lean_ui_webview_proto.h — wire protocol between LeanUI (lean_ui_webview_ipc.c) and
 * orb-webview-host (lean/OrbDesktop/webview-host). Shared by both sides; no dependencies.
 *
 * Transport: one AF_UNIX SOCK_SEQPACKET socketpair; LeanUI spawns the host with its end as
 * `--fd N`. Every packet is one message: an OrbWvHeader followed by `len` payload bytes,
 * little-endian, at most ORB_WV_MAX_PACKET bytes. Frames carry their fds in SCM_RIGHTS: one memfd,
 * or one fd per DMA-BUF plane when LeanUI announced ORB_WV_CAP_DMABUF.
 * See docs/ui/leanui-wpe.md. */
#ifndef LEAN_UI_WEBVIEW_PROTO_H
#define LEAN_UI_WEBVIEW_PROTO_H
#include <stdint.h>

#define ORB_WV_PROTO_VERSION 3u
#define ORB_WV_MAX_PLANES 4
#define ORB_WV_MAX_HELD 3 /* DMA-BUF frames LeanUI may hold at once */
#define ORB_WV_MAX_PACKET (1u << 20)

enum {
    /* LeanUI -> host */
    ORB_WV_RESIZE = 1,       /* u32 width, height, scale120 (scale * 120) */
    ORB_WV_LOAD_URI = 2,     /* utf-8 URI */
    ORB_WV_LOAD_HTML = 3,    /* utf-8 HTML */
    ORB_WV_EVAL_JS = 4,      /* u32 request id, utf-8 script */
    ORB_WV_POST_MESSAGE = 5, /* utf-8 message, delivered to window.__orbReceive(message) */
    ORB_WV_INPUT = 6,        /* u32 kind, i32 a, i32 b, u32 c, u32 mods (LeanUI.WebView.InputEvent), then utf-8
                                text for the IME kinds */
    ORB_WV_FRAME_DONE = 7,   /* u32 frame id: LeanUI no longer reads it (the host may reuse the buffer) */
    ORB_WV_CAPS = 8,         /* u32 ORB_WV_CAP_* flags, sent once after HELLO */
    ORB_WV_FRAME_SHOWN = 9,  /* u32 DMA-BUF frame id taken by LeanUI: WebKit may render the next one;
                                the buffer itself stays LeanUI's until FRAME_DONE */
    /* host -> LeanUI */
    ORB_WV_HELLO = 100,       /* u32 protocol version */
    ORB_WV_FRAME = 101,       /* OrbWvFrame; memfd of height * stride bytes, premultiplied BGRA */
    ORB_WV_MESSAGE = 102,     /* utf-8 body of a window.webkit.messageHandlers.orbNative message */
    ORB_WV_EVAL_RESULT = 103, /* u32 request id, u32 ok, utf-8 result or error */
    ORB_WV_LOAD_STATE = 104,  /* u32 WebKitLoadEvent (0 started .. 3 finished) */
    ORB_WV_CRASHED = 105,     /* the web process died; the host reloads the page */
    ORB_WV_FRAME_DMABUF = 106, /* OrbWvDmabuf; n_planes DMA-BUF fds, premultiplied, kept until FRAME_DONE */
};

/* Input kinds of ORB_WV_INPUT, as encoded by LeanUI.WebView.sendInput. */
enum {
    ORB_WV_IN_MOVE = 0,   /* a = x, b = y */
    ORB_WV_IN_BUTTON = 1, /* a = x, b = y, c = button | 0x10000 when pressed */
    ORB_WV_IN_SCROLL = 2, /* a = dx, b = dy (pixels) */
    ORB_WV_IN_KEY = 3,    /* a = evdev code (or XKB keysym with c & ORB_WV_KEY_KEYSYM), b = 1 pressed / 0 released */
    ORB_WV_IN_FOCUS = 4,  /* a = 1 focused / 0 unfocused */
    ORB_WV_IN_IME_COMMIT = 5,  /* delete a bytes before the caret and b after, then insert the text */
    ORB_WV_IN_IME_PREEDIT = 6, /* composition text with its cursor at byte a (empty: composition ends) */
};

/* ORB_WV_IN_KEY `c` flag: `a` is an XKB keysym (what LeanUI's Wayland seat reports) rather than an
 * evdev code; the host finds the physical key through its keymap. */
#define ORB_WV_KEY_KEYSYM 1u

/* Modifier bits in `mods` (same values as WPEModifiers). */
enum {
    ORB_WV_MOD_CTRL = 1u << 0,
    ORB_WV_MOD_SHIFT = 1u << 1,
    ORB_WV_MOD_ALT = 1u << 2,
    ORB_WV_MOD_META = 1u << 3,
};

/* Capabilities LeanUI announces with ORB_WV_CAPS. */
enum {
    ORB_WV_CAP_DMABUF = 1u << 0, /* LeanUI imports DMA-BUF frames into Vulkan: send them uncopied */
};

typedef struct {
    uint32_t type, len;
} OrbWvHeader;

typedef struct {
    uint32_t id, width, height, stride, fourcc;
} OrbWvFrame;

typedef struct {
    uint32_t id, width, height, fourcc;
    uint32_t modifier_lo, modifier_hi; /* DRM format modifier */
    uint32_t n_planes;
    uint32_t offsets[ORB_WV_MAX_PLANES], strides[ORB_WV_MAX_PLANES];
} OrbWvDmabuf;

#define ORB_WV_FOURCC_ARGB8888 0x34325241u /* DRM_FORMAT_ARGB8888: B,G,R,A bytes in memory */

#endif
