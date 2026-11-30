/* lean_ui_webview_ipc.h — LeanUI side of the orb-webview-host connection (lean_ui_webview_ipc.c). */
#ifndef LEAN_UI_WEBVIEW_IPC_H
#define LEAN_UI_WEBVIEW_IPC_H
#include "lean_ui_webview_proto.h"
#include <stddef.h>

typedef struct LeanUiWvHost LeanUiWvHost;
typedef void (*LeanUiWvMsgFn)(void *ctx, const char *msg, size_t len);

/* Path of the host binary: $ORB_WEBVIEW_HOST, else orb-webview-host next to this executable.
 * NULL when ORB_WEBVIEW_BACKEND=software or no executable host is found. */
const char *lean_ui_wvh_path(void);
/* Spawns the host and waits for its HELLO; NULL on any failure (the caller falls back to software). */
LeanUiWvHost *lean_ui_wvh_spawn(uint32_t width, uint32_t height, uint32_t scale120);
void lean_ui_wvh_close(LeanUiWvHost *h);
int lean_ui_wvh_send(LeanUiWvHost *h, uint32_t type, const void *a, size_t alen, const void *b, size_t blen);
/* Handles every pending message, waiting up to timeout_ms for the first one. Page messages go to
 * on_msg. Returns -1 once the host is gone. */
int lean_ui_wvh_pump(LeanUiWvHost *h, int timeout_ms, LeanUiWvMsgFn on_msg, void *ctx);
/* Copies the newest unread frame as premultiplied RGBA into *rgba (grown as needed) and
 * acknowledges it. Returns 1 for a new frame, 0 for none. */
int lean_ui_wvh_take_frame(LeanUiWvHost *h, uint8_t **rgba, size_t *cap, uint32_t *w, uint32_t *ht);
/* Evaluates a script and waits for its result or error message (malloc'd; *ok tells which).
 * NULL on timeout or host loss. */
char *lean_ui_wvh_eval(LeanUiWvHost *h, const char *script, int timeout_ms, int *ok, LeanUiWvMsgFn on_msg, void *ctx);

#endif
