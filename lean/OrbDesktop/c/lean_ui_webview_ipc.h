/* lean_ui_webview_ipc.h — LeanUI side of the orb-webview-host connection (lean_ui_webview_ipc.c). */
#ifndef LEAN_UI_WEBVIEW_IPC_H
#define LEAN_UI_WEBVIEW_IPC_H
#include "lean_ui_webview_proto.h"
#include <stddef.h>

#include <sys/types.h>

typedef void (*LeanUiWvMsgFn)(void *ctx, const char *msg, size_t len);

/* One frame the host sent: a memfd (ORB_WV_FRAME) or DMA-BUF planes (ORB_WV_FRAME_DMABUF). */
typedef struct {
    uint32_t type; /* 0 when empty */
    OrbWvFrame shm;
    OrbWvDmabuf dmabuf;
    int fds[ORB_WV_MAX_PLANES], nfds;
} LeanUiWvFrame;

/* Connection state, shared by lean_ui_webview_ipc.c and lean_ui_webview_spawn.c. */
typedef struct LeanUiWvHost {
    int sock;
    pid_t pid;
    LeanUiWvFrame pending; /* newest frame not taken yet */
    LeanUiWvFrame held[ORB_WV_MAX_HELD]; /* DMA-BUF frames handed to the caller, until released */
    uint32_t eval_seq, eval_want, eval_done, eval_ok;
    char *eval_out;
    uint8_t *buf;
} LeanUiWvHost;

/* Path of the host binary: $ORB_WEBVIEW_HOST, else orb-webview-host next to this executable.
 * NULL when ORB_WEBVIEW_BACKEND=software or no executable host is found. */
const char *lean_ui_wvh_path(void);
/* Spawns the host and waits for its HELLO; NULL on any failure (the caller falls back to software).
 * With `caps` (ORB_WV_CAP_*) non-zero, announces them: ORB_WV_CAP_DMABUF asks for DMA-BUF frames. */
LeanUiWvHost *lean_ui_wvh_spawn(uint32_t width, uint32_t height, uint32_t scale120, uint32_t caps);
void lean_ui_wvh_close(LeanUiWvHost *h);
int lean_ui_wvh_send(LeanUiWvHost *h, uint32_t type, const void *a, size_t alen, const void *b, size_t blen);
/* Handles every pending message, waiting up to timeout_ms for the first one. Page messages go to
 * on_msg. Returns -1 once the host is gone. */
int lean_ui_wvh_pump(LeanUiWvHost *h, int timeout_ms, LeanUiWvMsgFn on_msg, void *ctx);
/* Copies the newest unread memfd frame as premultiplied RGBA into *rgba (grown as needed) and
 * acknowledges it. Returns 1 for a new frame, 0 for none (or when the newest frame is a DMA-BUF). */
int lean_ui_wvh_take_frame(LeanUiWvHost *h, uint8_t **rgba, size_t *cap, uint32_t *w, uint32_t *ht);
/* Takes the newest unread DMA-BUF frame and tells the host (ORB_WV_FRAME_SHOWN), so WebKit renders
 * the next one into another buffer: *out gets its description and fds, owned by `h` and valid until
 * lean_ui_wvh_release_id(dmabuf.id) or close. Returns 1 for a new frame, 0 for none (or while
 * ORB_WV_MAX_HELD frames are held: the host waits for a release before WebKit renders more). */
int lean_ui_wvh_take_dmabuf(LeanUiWvHost *h, LeanUiWvFrame *out);
/* Releases a taken DMA-BUF frame once nothing samples it any more (no-op for an unknown id). */
void lean_ui_wvh_release_id(LeanUiWvHost *h, uint32_t id);
/* Closes the fds of `f` and acknowledges it to the host. */
void lean_ui_wvh_release(LeanUiWvHost *h, LeanUiWvFrame *f);
/* Evaluates a script and waits for its result or error message (malloc'd; *ok tells which).
 * NULL on timeout or host loss. */
char *lean_ui_wvh_eval(LeanUiWvHost *h, const char *script, int timeout_ms, int *ok, LeanUiWvMsgFn on_msg, void *ctx);

#endif
