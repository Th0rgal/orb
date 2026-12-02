/* orb-webview-host: runs one WPE WebKit web view off screen for LeanUI.
 *   orb-webview-host --fd N [--size WxH] [--scale120 S]
 * N is a SOCK_SEQPACKET socket created by LeanUI (lean_ui_webview_ipc.c). The host exits when
 * LeanUI closes it. Messages: lean_ui_webview_proto.h. */
#define _GNU_SOURCE
#include "host.h"
#include <errno.h>
#include <glib-unix.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

OrbHost orb_host;

int orb_host_send(uint32_t type, const void *a, size_t alen, const void *b, size_t blen, const int *fds, int nfds) {
    OrbWvHeader h = {type, (uint32_t)(alen + blen)};
    if (sizeof h + alen + blen > ORB_WV_MAX_PACKET || nfds < 0 || nfds > ORB_WV_MAX_PLANES) return -1;
    struct iovec iov[3] = {{&h, sizeof h}, {(void *)a, alen}, {(void *)b, blen}};
    union { struct cmsghdr c; char buf[CMSG_SPACE(sizeof(int) * ORB_WV_MAX_PLANES)]; } u;
    struct msghdr m = {.msg_iov = iov, .msg_iovlen = 3};
    if (nfds > 0) {
        memset(&u, 0, sizeof u);
        m.msg_control = u.buf;
        m.msg_controllen = CMSG_SPACE(sizeof(int) * (size_t)nfds);
        struct cmsghdr *c = CMSG_FIRSTHDR(&m);
        c->cmsg_level = SOL_SOCKET;
        c->cmsg_type = SCM_RIGHTS;
        c->cmsg_len = CMSG_LEN(sizeof(int) * (size_t)nfds);
        memcpy(CMSG_DATA(c), fds, sizeof(int) * (size_t)nfds);
    }
    ssize_t n;
    do n = sendmsg(orb_host.sock, &m, MSG_NOSIGNAL); while (n < 0 && errno == EINTR);
    return n < 0 ? -1 : 0;
}

static uint32_t u32_at(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }

/* Payload strings are not NUL-terminated on the wire. */
static char *str_at(const uint8_t *p, size_t n) { return g_strndup((const char *)p, n); }

static void dispatch(uint32_t type, const uint8_t *p, size_t n) {
    char *s = NULL;
    switch (type) {
    case ORB_WV_RESIZE:
        if (n >= 12) orb_view_resize(u32_at(p), u32_at(p + 4), u32_at(p + 8));
        break;
    case ORB_WV_LOAD_URI:
        webkit_web_view_load_uri(orb_host.web, s = str_at(p, n));
        break;
    case ORB_WV_LOAD_HTML:
        webkit_web_view_load_html(orb_host.web, s = str_at(p, n), NULL);
        break;
    case ORB_WV_EVAL_JS:
        if (n >= 4) orb_view_eval(u32_at(p), s = str_at(p + 4, n - 4));
        break;
    case ORB_WV_POST_MESSAGE:
        orb_view_post(s = str_at(p, n));
        break;
    case ORB_WV_INPUT:
        if (n >= 20)
            orb_view_input(u32_at(p), (int32_t)u32_at(p + 4), (int32_t)u32_at(p + 8), u32_at(p + 12), u32_at(p + 16),
                           (const char *)p + 20, n - 20);
        break;
    case ORB_WV_FRAME_DONE:
        if (n >= 4) orb_view_frame_done(u32_at(p));
        break;
    case ORB_WV_FRAME_SHOWN:
        if (n >= 4) orb_view_frame_shown(u32_at(p));
        break;
    case ORB_WV_CAPS:
        if (n >= 4) orb_host.dmabuf_ok = (u32_at(p) & ORB_WV_CAP_DMABUF) != 0;
        break;
    default:
        g_warning("orb-webview-host: unknown message %u", type);
    }
    g_free(s);
}

static gboolean on_socket(int fd, GIOCondition cond, gpointer data) {
    (void)data;
    static uint8_t buf[ORB_WV_MAX_PACKET];
    for (;;) {
        ssize_t n = recv(fd, buf, sizeof buf, MSG_DONTWAIT);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) && !(cond & (G_IO_HUP | G_IO_ERR))) return G_SOURCE_CONTINUE;
        if (n <= 0) break; /* LeanUI went away */
        OrbWvHeader h;
        if ((size_t)n < sizeof h) continue;
        memcpy(&h, buf, sizeof h);
        if (h.len != (size_t)n - sizeof h) continue;
        dispatch(h.type, buf + sizeof h, h.len);
    }
    g_main_loop_quit(orb_host.loop);
    return G_SOURCE_REMOVE;
}

static int usage(void) {
    fprintf(stderr, "usage: orb-webview-host --fd N [--size WxH] [--scale120 S]\n");
    return 2;
}

int main(int argc, char **argv) {
    unsigned w = 800, h = 600, scale120 = 120;
    orb_host.sock = -1;
    for (int i = 1; i + 1 < argc; i += 2) {
        if (!strcmp(argv[i], "--fd")) orb_host.sock = atoi(argv[i + 1]);
        else if (!strcmp(argv[i], "--size") && sscanf(argv[i + 1], "%ux%u", &w, &h) == 2) {}
        else if (!strcmp(argv[i], "--scale120")) scale120 = (unsigned)atoi(argv[i + 1]);
        else return usage();
    }
    int type = 0;
    socklen_t tl = sizeof type;
    if (orb_host.sock < 0 || getsockopt(orb_host.sock, SOL_SOCKET, SO_TYPE, &type, &tl) || type != SOCK_SEQPACKET) return usage();
    int sz = (int)ORB_WV_MAX_PACKET;
    setsockopt(orb_host.sock, SOL_SOCKET, SO_SNDBUF, &sz, sizeof sz);
    setsockopt(orb_host.sock, SOL_SOCKET, SO_RCVBUF, &sz, sizeof sz);

    orb_host.loop = g_main_loop_new(NULL, FALSE);
    if (orb_locald_start()) return 1;
    if (orb_view_start(w, h, scale120)) return orb_locald_stop(), 1;
    uint32_t version = ORB_WV_PROTO_VERSION;
    if (orb_host_send(ORB_WV_HELLO, &version, 4, NULL, 0, NULL, 0)) return 1;
    g_unix_fd_add(orb_host.sock, G_IO_IN | G_IO_HUP | G_IO_ERR, on_socket, NULL);
    g_main_loop_run(orb_host.loop);
    orb_locald_stop();
    return 0;
}
