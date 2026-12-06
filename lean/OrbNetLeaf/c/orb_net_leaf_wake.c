/*
  orb_net_leaf_wake.c: Event-driven poll(2) + nonblocking wakeup pipe for H2Pool
  persistent TLS sessions so idle HTTP/2 workers block at 0% CPU and zero heap
  allocations while waking in microseconds when outbound requests enqueue.
*/
#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include <lean/lean.h>
#include "orb_net_leaf.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <unistd.h>

LEAN_EXPORT lean_obj_res orb_net_leaf_wake_open(lean_obj_arg w) {
    (void)w;
    int fds[2];
    if (pipe(fds) != 0)
        return lean_io_result_mk_ok(lean_box_uint64(0xFFFFFFFFFFFFFFFFULL));
    for (int i = 0; i < 2; i++) {
        (void)fcntl(fds[i], F_SETFD, FD_CLOEXEC);
        int fl = fcntl(fds[i], F_GETFL, 0);
        if (fl >= 0) (void)fcntl(fds[i], F_SETFL, fl | O_NONBLOCK);
    }
    uint64_t packed = ((uint64_t)(uint32_t)fds[0] << 32) | (uint64_t)(uint32_t)fds[1];
    return lean_io_result_mk_ok(lean_box_uint64(packed));
}

LEAN_EXPORT lean_obj_res orb_net_leaf_wake_signal(uint32_t wfd, lean_obj_arg w) {
    (void)w;
    if (wfd != 0xFFFFFFFFU) {
        uint8_t b = 1;
        ssize_t r = write((int)wfd, &b, 1);
        (void)r;
    }
    return lean_io_result_mk_ok(lean_box(0));
}

LEAN_EXPORT lean_obj_res orb_net_leaf_wake_close(uint32_t rfd, uint32_t wfd, lean_obj_arg w) {
    (void)w;
    if (rfd != 0xFFFFFFFFU) (void)close((int)rfd);
    if (wfd != 0xFFFFFFFFU && wfd != rfd) (void)close((int)wfd);
    return lean_io_result_mk_ok(lean_box(0));
}

/* Returns: 0 = timeout, 1 = TLS socket readable/EOF/buffered, 2 = wake pipe signaled, 3 = closed */
LEAN_EXPORT lean_obj_res orb_net_leaf_tls_wait(b_lean_obj_arg h_obj, uint32_t wake_rfd, uint32_t timeout_ms, lean_obj_arg w) {
    (void)w;
    onl_tls_t *s = (onl_tls_t *)lean_get_external_data(h_obj);
    if (!s) return lean_io_result_mk_ok(lean_box(3));
    pthread_mutex_lock(&s->mu);
    if (!s->ssl || s->fd < 0) {
        pthread_mutex_unlock(&s->mu);
        return lean_io_result_mk_ok(lean_box(3));
    }
    if (SSL_pending(s->ssl) > 0) {
        pthread_mutex_unlock(&s->mu);
        return lean_io_result_mk_ok(lean_box(1));
    }
    int fd = s->fd;
    pthread_mutex_unlock(&s->mu);

    struct pollfd pfds[2] = {
        { .fd = fd, .events = POLLIN, .revents = 0 },
        { .fd = (int)wake_rfd, .events = POLLIN, .revents = 0 }
    };
    nfds_t nfds = wake_rfd != 0xFFFFFFFFU ? 2 : 1;
    int pms = timeout_ms > 0x7FFFFFFFU ? 0x7FFFFFFF : (int)timeout_ms;
    int pr = poll(pfds, nfds, pms);
    if (pr < 0 && errno == EINTR) return lean_io_result_mk_ok(lean_box(0));
    if (pr < 0) return lean_io_result_mk_ok(lean_box(3));
    if (nfds == 2 && (pfds[1].revents & (POLLIN | POLLHUP | POLLERR))) {
        uint8_t drain[64];
        while (read((int)wake_rfd, drain, sizeof(drain)) > 0) {}
    }
    if (pfds[0].revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL))
        return lean_io_result_mk_ok(lean_box(1));
    if (nfds == 2 && (pfds[1].revents & (POLLIN | POLLHUP | POLLERR)))
        return lean_io_result_mk_ok(lean_box(2));
    return lean_io_result_mk_ok(lean_box(0));
}
