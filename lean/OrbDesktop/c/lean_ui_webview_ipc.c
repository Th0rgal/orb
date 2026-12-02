/* lean_ui_webview_ipc.c — messages and frames between LeanUI and orb-webview-host (WPE WebKit,
 * out of process), per lean_ui_webview_proto.h; process start/stop and eval are in
 * lean_ui_webview_spawn.c. Must stay <= 220 LOC and build with -Wall -Wextra -Werror. */
#define _GNU_SOURCE
#include "lean_ui_webview_ipc.h"
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>

int lean_ui_wvh_send(LeanUiWvHost *h, uint32_t type, const void *a, size_t alen, const void *b, size_t blen) {
    OrbWvHeader hd = {type, (uint32_t)(alen + blen)};
    if (!h || h->sock < 0 || sizeof hd + alen + blen > ORB_WV_MAX_PACKET) return -1;
    struct iovec iov[3] = {{&hd, sizeof hd}, {(void *)a, alen}, {(void *)b, blen}};
    struct msghdr m = {.msg_iov = iov, .msg_iovlen = 3};
    ssize_t n;
    do n = sendmsg(h->sock, &m, MSG_NOSIGNAL); while (n < 0 && errno == EINTR);
    return n < 0 ? -1 : 0;
}

void lean_ui_wvh_release(LeanUiWvHost *h, LeanUiWvFrame *f) {
    if (!f->type) return;
    for (int i = 0; i < f->nfds; i++) close(f->fds[i]);
    uint32_t id = f->type == ORB_WV_FRAME ? f->shm.id : f->dmabuf.id;
    lean_ui_wvh_send(h, ORB_WV_FRAME_DONE, &id, 4, NULL, 0);
    memset(f, 0, sizeof *f);
}

static void close_fds(int *fds, int n) {
    for (int i = 0; i < n; i++) close(fds[i]);
}

static void handle(LeanUiWvHost *h, uint32_t type, const uint8_t *p, size_t n, int *fds, int nfds,
                   LeanUiWvMsgFn on_msg, void *ctx) {
    uint32_t a = 0, b = 0;
    if (n >= 4) memcpy(&a, p, 4);
    if (n >= 8) memcpy(&b, p + 4, 4);
    int shm = type == ORB_WV_FRAME && nfds == 1 && n >= sizeof(OrbWvFrame);
    OrbWvDmabuf d;
    if (type == ORB_WV_FRAME_DMABUF && n >= sizeof d) memcpy(&d, p, sizeof d);
    int dma = type == ORB_WV_FRAME_DMABUF && n >= sizeof d && d.n_planes >= 1 && d.n_planes <= ORB_WV_MAX_PLANES &&
              (int)d.n_planes == nfds;
    if (shm || dma) {
        lean_ui_wvh_release(h, &h->pending); /* an older frame nobody read: skip it */
        h->pending.type = type;
        if (shm) memcpy(&h->pending.shm, p, sizeof h->pending.shm);
        else h->pending.dmabuf = d;
        memcpy(h->pending.fds, fds, sizeof(int) * (size_t)nfds);
        h->pending.nfds = nfds;
        return;
    }
    close_fds(fds, nfds);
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
        union { struct cmsghdr c; char b[CMSG_SPACE(sizeof(int) * ORB_WV_MAX_PLANES)]; } u;
        struct iovec iov = {h->buf, ORB_WV_MAX_PACKET};
        struct msghdr m = {.msg_iov = &iov, .msg_iovlen = 1, .msg_control = u.b, .msg_controllen = sizeof u.b};
        ssize_t n = recvmsg(h->sock, &m, MSG_DONTWAIT | MSG_CMSG_CLOEXEC);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
        int fds[ORB_WV_MAX_PLANES], nfds = 0;
        for (struct cmsghdr *c = n >= 0 ? CMSG_FIRSTHDR(&m) : NULL; c; c = CMSG_NXTHDR(&m, c)) {
            if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
            int k = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int)), *src = (int *)(void *)CMSG_DATA(c);
            for (int i = 0; i < k; i++) {
                if (nfds < ORB_WV_MAX_PLANES) fds[nfds++] = src[i];
                else close(src[i]);
            }
        }
        if (n <= 0) {
            close_fds(fds, nfds);
            close(h->sock);
            h->sock = -1;
            return -1;
        }
        OrbWvHeader hd; /* a truncated packet or fd list is dropped whole */
        if ((size_t)n < sizeof hd || (m.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) ||
            (memcpy(&hd, h->buf, sizeof hd), hd.len != (size_t)n - sizeof hd)) {
            close_fds(fds, nfds);
            continue;
        }
        handle(h, hd.type, h->buf + sizeof hd, hd.len, fds, nfds, on_msg, ctx);
        if (h->sock < 0) return -1;
    }
}

int lean_ui_wvh_take_frame(LeanUiWvHost *h, uint8_t **rgba, size_t *cap, uint32_t *w, uint32_t *ht) {
    if (!h || h->pending.type != ORB_WV_FRAME) return 0;
    OrbWvFrame f = h->pending.shm;
    size_t row = (size_t)f.width * 4, need = row * f.height, size = (size_t)f.stride * f.height;
    if (f.fourcc != ORB_WV_FOURCC_ARGB8888 || f.stride < row || need == 0) return lean_ui_wvh_release(h, &h->pending), 0;
    if (need > *cap) {
        uint8_t *p = realloc(*rgba, need);
        if (!p) return lean_ui_wvh_release(h, &h->pending), 0;
        *rgba = p;
        *cap = need;
    }
    const uint8_t *src = mmap(NULL, size, PROT_READ, MAP_SHARED, h->pending.fds[0], 0);
    if (src == MAP_FAILED) return lean_ui_wvh_release(h, &h->pending), 0;
    for (uint32_t y = 0; y < f.height; y++) {
        const uint8_t *s = src + (size_t)y * f.stride;
        uint8_t *d = *rgba + (size_t)y * row;
        for (uint32_t x = 0; x < f.width; x++, s += 4, d += 4) d[0] = s[2], d[1] = s[1], d[2] = s[0], d[3] = s[3];
    }
    munmap((void *)src, size);
    lean_ui_wvh_release(h, &h->pending);
    *w = f.width;
    *ht = f.height;
    return 1;
}

int lean_ui_wvh_take_dmabuf(LeanUiWvHost *h, LeanUiWvFrame *out) {
    if (!h || h->pending.type != ORB_WV_FRAME_DMABUF) return 0;
    LeanUiWvFrame *slot = &h->held[0];
    for (int i = 0; i < ORB_WV_MAX_HELD; i++) {
        if (!h->held[i].type) { slot = &h->held[i]; break; }
        if (h->held[i].dmabuf.id < slot->dmabuf.id) slot = &h->held[i];
    }
    lean_ui_wvh_release(h, slot); /* no-op for a free slot */
    *slot = h->pending;
    memset(&h->pending, 0, sizeof h->pending);
    lean_ui_wvh_send(h, ORB_WV_FRAME_SHOWN, &slot->dmabuf.id, 4, NULL, 0);
    *out = *slot;
    return 1;
}

void lean_ui_wvh_release_id(LeanUiWvHost *h, uint32_t id) {
    for (int i = 0; h && i < ORB_WV_MAX_HELD; i++)
        if (h->held[i].type && h->held[i].dmabuf.id == id) lean_ui_wvh_release(h, &h->held[i]);
}
