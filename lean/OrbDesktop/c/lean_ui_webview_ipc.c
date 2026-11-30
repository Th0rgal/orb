/* lean_ui_webview_ipc.c — spawns orb-webview-host (WPE WebKit, out of process) and speaks
 * lean_ui_webview_proto.h with it. Must stay <= 220 LOC and build with -Wall -Wextra -Werror. */
#define _GNU_SOURCE
#include "lean_ui_webview_ipc.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

struct LeanUiWvHost {
    int sock, frame_fd;
    pid_t pid;
    OrbWvFrame frame;
    uint32_t eval_seq, eval_want, eval_done, eval_ok;
    char *eval_out;
    uint8_t *buf;
};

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

int lean_ui_wvh_send(LeanUiWvHost *h, uint32_t type, const void *a, size_t alen, const void *b, size_t blen) {
    OrbWvHeader hd = {type, (uint32_t)(alen + blen)};
    if (!h || h->sock < 0 || sizeof hd + alen + blen > ORB_WV_MAX_PACKET) return -1;
    struct iovec iov[3] = {{&hd, sizeof hd}, {(void *)a, alen}, {(void *)b, blen}};
    struct msghdr m = {.msg_iov = iov, .msg_iovlen = 3};
    ssize_t n;
    do n = sendmsg(h->sock, &m, MSG_NOSIGNAL); while (n < 0 && errno == EINTR);
    return n < 0 ? -1 : 0;
}

static void ack(LeanUiWvHost *h) {
    if (h->frame_fd < 0) return;
    close(h->frame_fd);
    h->frame_fd = -1;
    lean_ui_wvh_send(h, ORB_WV_FRAME_DONE, &h->frame.id, 4, NULL, 0);
}

static void handle(LeanUiWvHost *h, uint32_t type, const uint8_t *p, size_t n, int fd, LeanUiWvMsgFn on_msg, void *ctx) {
    uint32_t a = 0, b = 0;
    if (n >= 4) memcpy(&a, p, 4);
    if (n >= 8) memcpy(&b, p + 4, 4);
    if (type == ORB_WV_FRAME && fd >= 0 && n >= sizeof(OrbWvFrame)) {
        ack(h); /* an older frame nobody read: skip it */
        memcpy(&h->frame, p, sizeof h->frame);
        h->frame_fd = fd;
        return;
    }
    if (fd >= 0) close(fd);
    if (type == ORB_WV_MESSAGE && on_msg) on_msg(ctx, (const char *)p, n);
    else if (type == ORB_WV_EVAL_RESULT && n >= 8 && a == h->eval_want) {
        free(h->eval_out);
        h->eval_out = strndup((const char *)p + 8, n - 8);
        h->eval_done = 1;
        h->eval_ok = b;
    } else if (type == ORB_WV_HELLO && a != ORB_WV_PROTO_VERSION) {
        fprintf(stderr, "orb-webview-host: protocol %u, expected %u\n", a, ORB_WV_PROTO_VERSION);
        close(h->sock);
        h->sock = -1;
    }
}

int lean_ui_wvh_pump(LeanUiWvHost *h, int timeout_ms, LeanUiWvMsgFn on_msg, void *ctx) {
    if (!h || h->sock < 0) return -1;
    struct pollfd pfd = {h->sock, POLLIN, 0};
    if (timeout_ms > 0 && poll(&pfd, 1, timeout_ms) <= 0) return 0;
    for (;;) {
        union { struct cmsghdr c; char b[CMSG_SPACE(sizeof(int))]; } u;
        struct iovec iov = {h->buf, ORB_WV_MAX_PACKET};
        struct msghdr m = {.msg_iov = &iov, .msg_iovlen = 1, .msg_control = u.b, .msg_controllen = sizeof u.b};
        ssize_t n = recvmsg(h->sock, &m, MSG_DONTWAIT | MSG_CMSG_CLOEXEC);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
        if (n <= 0) {
            close(h->sock);
            h->sock = -1;
            return -1;
        }
        int fd = -1;
        struct cmsghdr *c = CMSG_FIRSTHDR(&m);
        if (c && c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS) memcpy(&fd, CMSG_DATA(c), sizeof fd);
        OrbWvHeader hd;
        if ((size_t)n < sizeof hd || (memcpy(&hd, h->buf, sizeof hd), hd.len != (size_t)n - sizeof hd)) {
            if (fd >= 0) close(fd);
            continue;
        }
        handle(h, hd.type, h->buf + sizeof hd, hd.len, fd, on_msg, ctx);
        if (h->sock < 0) return -1;
    }
}

static long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

LeanUiWvHost *lean_ui_wvh_spawn(uint32_t width, uint32_t height, uint32_t scale120) {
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
    h->frame_fd = -1;
    int sz = (int)ORB_WV_MAX_PACKET;
    setsockopt(h->sock, SOL_SOCKET, SO_RCVBUF, &sz, sizeof sz);
    setsockopt(h->sock, SOL_SOCKET, SO_SNDBUF, &sz, sizeof sz);
    /* The HELLO proves the host linked, started WebKit and speaks our protocol. */
    struct pollfd pfd = {h->sock, POLLIN, 0};
    if (poll(&pfd, 1, 15000) <= 0 || lean_ui_wvh_pump(h, 0, NULL, NULL) < 0) {
        lean_ui_wvh_close(h);
        return NULL;
    }
    return h;
}

void lean_ui_wvh_close(LeanUiWvHost *h) {
    if (!h) return;
    if (h->frame_fd >= 0) close(h->frame_fd);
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

int lean_ui_wvh_take_frame(LeanUiWvHost *h, uint8_t **rgba, size_t *cap, uint32_t *w, uint32_t *ht) {
    if (!h || h->frame_fd < 0) return 0;
    OrbWvFrame f = h->frame;
    size_t row = (size_t)f.width * 4, need = row * f.height, size = (size_t)f.stride * f.height;
    if (f.fourcc != ORB_WV_FOURCC_ARGB8888 || f.stride < row || need == 0) return ack(h), 0;
    if (need > *cap) {
        uint8_t *p = realloc(*rgba, need);
        if (!p) return ack(h), 0;
        *rgba = p;
        *cap = need;
    }
    const uint8_t *src = mmap(NULL, size, PROT_READ, MAP_SHARED, h->frame_fd, 0);
    if (src == MAP_FAILED) return ack(h), 0;
    for (uint32_t y = 0; y < f.height; y++) {
        const uint8_t *s = src + (size_t)y * f.stride;
        uint8_t *d = *rgba + (size_t)y * row;
        for (uint32_t x = 0; x < f.width; x++, s += 4, d += 4) d[0] = s[2], d[1] = s[1], d[2] = s[0], d[3] = s[3];
    }
    munmap((void *)src, size);
    ack(h);
    *w = f.width;
    *ht = f.height;
    return 1;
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
