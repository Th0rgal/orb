#include <signal.h>
#include <stdio.h>
#include <sys/wait.h>
static volatile sig_atomic_t g_node_term, g_node_hup;
#include "../c/socket_wait.h"
#include <assert.h>
#include <sys/time.h>
static volatile sig_atomic_t signals_seen;
static void tick(int sig) { (void)sig; signals_seen++; }
int main(void) {
    struct sigaction action = { .sa_handler = tick };
    sigemptyset(&action.sa_mask);
    assert(sigaction(SIGALRM, &action, NULL) == 0);
    int pair[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    assert(orb_socket_wait(pair[0], 0) == 0);
    struct itimerval timer = { {0, 5000}, {0, 5000} };
    assert(setitimer(ITIMER_REAL, &timer, NULL) == 0);
    int64_t start = orb_socket_ms();
    assert(orb_socket_wait(pair[0], 60) == 0);
    assert(orb_socket_ms() - start >= 60 && orb_socket_ms() - start < 500);
    assert(signals_seen > 1);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        usleep(60000);
        _exit(write(pair[1], "x", 1) == 1 ? 0 : 1);
    }
    char data;
    assert(orb_socket_read(pair[0], &data, 1) == 1 && data == 'x');
    g_node_term = 1;
    assert(orb_socket_wait(pair[0], 1000) == -1 && errno == EINTR);
    g_node_term = 0;
    timer = (struct itimerval){0};
    assert(setitimer(ITIMER_REAL, &timer, NULL) == 0);
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    close(pair[1]);
    assert(orb_socket_read(pair[0], &data, 1) == 0);
    close(pair[0]);
    puts("PASS interrupted socket wait, deadline, read, termination and EOF");
}
