/* lean_ui_webview_spawn.c — starts, stops and evaluates scripts in orb-webview-host (see
 * lean_ui_webview_ipc.c for the messages). Must stay <= 220 LOC and build with -Wall -Wextra -Werror. */
#define _GNU_SOURCE
#include "lean_ui_webview_ipc.h"
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

const char *lean_ui_wvh_path(void) {
    static char path[PATH_MAX];
    const char *b = getenv("ORB_WEBVIEW_BACKEND"), *env = getenv("ORB_WEBVIEW_HOST");
    if (b && strcmp(b, "software") == 0) return NULL;
    if (env && *env) return access(env, X_OK) == 0 ? env : NULL;
    ssize_t n = readlink("/proc/self/exe", path, sizeof path - 32);
    if (n <= 0) return NULL;
    path[n] = '\0';
    char *slash = strrchr(path, '/');
    if (!slash) return NULL;
    strcpy(slash + 1, "orb-webview-host");
    return access(path, X_OK) == 0 ? path : NULL;
}

static long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

LeanUiWvHost *lean_ui_wvh_spawn(uint32_t width, uint32_t height, uint32_t scale120, uint32_t caps) {
    const char *path = lean_ui_wvh_path();
    int sv[2];
    if (!path || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv)) return NULL;
    LeanUiWvHost *h = calloc(1, sizeof *h);
    if (h) h->buf = malloc(ORB_WV_MAX_PACKET);
    /* The child end becomes fd 3 in the host; park it above 3 first so dup2 always clears CLOEXEC. */
    int child = fcntl(sv[1], F_DUPFD_CLOEXEC, 10);
    close(sv[1]);
    char size[32], scale[16];
    snprintf(size, sizeof size, "%ux%u", width ? width : 1, height ? height : 1);
    snprintf(scale, sizeof scale, "%u", scale120 ? scale120 : 120);
    char *argv[] = {(char *)path, "--fd", "3", "--size", size, "--scale120", scale, NULL};
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, child, 3);
    int rc = (!h || !h->buf || child < 0) ? -1 : posix_spawn(&h->pid, path, &fa, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&fa);
    if (child >= 0) close(child);
    if (rc) {
        close(sv[0]);
        if (h) free(h->buf);
        free(h);
        return NULL;
    }
    h->sock = sv[0];
    int sz = (int)ORB_WV_MAX_PACKET;
    setsockopt(h->sock, SOL_SOCKET, SO_RCVBUF, &sz, sizeof sz);
    setsockopt(h->sock, SOL_SOCKET, SO_SNDBUF, &sz, sizeof sz);
    /* The HELLO proves the host linked, started WebKit and speaks our protocol. */
    struct pollfd pfd = {h->sock, POLLIN, 0};
    if (poll(&pfd, 1, 15000) <= 0 || lean_ui_wvh_pump(h, 0, NULL, NULL) < 0) {
        lean_ui_wvh_close(h);
        return NULL;
    }
    if (caps) lean_ui_wvh_send(h, ORB_WV_CAPS, &caps, 4, NULL, 0);
    return h;
}

void lean_ui_wvh_close(LeanUiWvHost *h) {
    if (!h) return;
    lean_ui_wvh_release(h, &h->pending);
    for (int i = 0; i < ORB_WV_MAX_HELD; i++) lean_ui_wvh_release(h, &h->held[i]);
    if (h->sock >= 0) close(h->sock); /* the host exits on EOF */
    if (h->pid > 0 && waitpid(h->pid, NULL, WNOHANG) == 0) {
        long end = now_ms() + 2000;
        while (now_ms() < end && waitpid(h->pid, NULL, WNOHANG) == 0) usleep(10000);
        if (waitpid(h->pid, NULL, WNOHANG) == 0) {
            kill(h->pid, SIGKILL);
            waitpid(h->pid, NULL, 0);
        }
    }
    free(h->eval_out);
    free(h->buf);
    free(h);
}

char *lean_ui_wvh_eval(LeanUiWvHost *h, const char *script, int timeout_ms, int *ok, LeanUiWvMsgFn on_msg, void *ctx) {
    if (!h) return NULL;
    h->eval_want = ++h->eval_seq;
    h->eval_done = 0;
    if (lean_ui_wvh_send(h, ORB_WV_EVAL_JS, &h->eval_want, 4, script, strlen(script))) return NULL;
    for (long end = now_ms() + timeout_ms; !h->eval_done && now_ms() < end;)
        if (lean_ui_wvh_pump(h, (int)(end - now_ms()), on_msg, ctx) < 0) return NULL;
    if (!h->eval_done) return NULL;
    *ok = (int)h->eval_ok;
    char *out = h->eval_out;
    h->eval_out = NULL;
    return out;
}
