#pragma once
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <stdint.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

/* Lean runtime signals may interrupt a socket wait. Share one monotonic
 * budget across retries and keep termination/reload signals responsive.
 * The separate child setup handshake intentionally fails on interruption. */
static int64_t orb_socket_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return -1;
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int orb_socket_wait(int fd, uint32_t timeout_ms) {
    int64_t start = orb_socket_ms();
    if (start < 0) return -1;
    int64_t remaining = timeout_ms;
    for (;;) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int rc = poll(&pfd, 1, remaining > INT_MAX ? INT_MAX : (int)remaining);
        if (rc > 0) return rc;
        if (rc < 0 && (errno != EINTR || g_node_term || g_node_hup)) return -1;
        if (rc == 0 && remaining <= INT_MAX) return 0;
        int64_t now = orb_socket_ms();
        if (now < start) return -1;
        remaining = start + timeout_ms - now;
        if (remaining <= 0) return 0;
    }
}

static ssize_t orb_socket_read(int fd, void *buf, size_t cap) {
    int64_t start = orb_socket_ms();
    if (start < 0) return -1;
    ssize_t n = read(fd, buf, cap);
    if (n >= 0 || errno != EINTR || g_node_term || g_node_hup) return n;
    /* Accepted clients have SO_RCVTIMEO=30s. Use nonblocking recv after
     * interruption so a second read cannot restart a full kernel timeout. */
    int64_t now = orb_socket_ms();
    if (now < 0) return -1;
    int64_t deadline = start + 30000;
    while (now < deadline && !g_node_term && !g_node_hup) {
        if (orb_socket_wait(fd, (uint32_t)(deadline - now)) <= 0) return -1;
        n = recv(fd, buf, cap, MSG_DONTWAIT);
        if (n >= 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)) return n;
        now = orb_socket_ms();
        if (now < 0) break;
    }
    return -1;
}
