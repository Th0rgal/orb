/* orb-locald for the LeanUI WPE shell, started the way linux_shell/main.c starts it: when
 * ORB_LOCALD_BIN is set and ORB_LOCALD_PORT is not, pick a free loopback port and a CSPRNG token,
 * export both (host_shell.c wires them into the bridge), and run orb-locald with the GTK shell's
 * environment whitelist. It dies with the host (PR_SET_PDEATHSIG). */
#define _GNU_SOURCE
#include "host.h"
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

static pid_t locald_pid = -1;

/* Each window owns its loopback daemon and per-launch secret; avoid port collisions. */
static unsigned pick_free_port(unsigned preferred) {
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK), .sin_port = htons((uint16_t)preferred)};
    socklen_t len = sizeof addr;
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return 0;
    if (preferred && bind(fd, (struct sockaddr *)&addr, sizeof addr) == 0) return close(fd), preferred;
    addr.sin_port = 0;
    int ok = bind(fd, (struct sockaddr *)&addr, sizeof addr) == 0 && getsockname(fd, (struct sockaddr *)&addr, &len) == 0;
    return close(fd), ok ? ntohs(addr.sin_port) : 0;
}

static int csprng_hex(char out[65]) {
    unsigned char raw[32];
    int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    for (size_t got = 0; got < sizeof raw;) {
        ssize_t n = read(fd, raw + got, sizeof raw - got);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return close(fd), -1;
        got += (size_t)n;
    }
    close(fd);
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < 32; ++i) out[i * 2] = hex[raw[i] >> 4], out[i * 2 + 1] = hex[raw[i] & 15];
    return out[64] = '\0', 0;
}

/* Returns 0 when orb-locald runs (or was not requested), -1 when it could not be started. */
int orb_locald_start(void) {
    const char *bin = getenv("ORB_LOCALD_BIN"), *port_env = getenv("ORB_LOCALD_PORT");
    if (!bin || !*bin || (port_env && *port_env)) return 0;
    unsigned port = pick_free_port(19479);
    char token[65], ps[16];
    if (!port || csprng_hex(token)) return -1;
    snprintf(ps, sizeof ps, "%u", port);
    setenv("ORB_LOCALD_PORT", ps, 1);
    setenv("ORB_LOCALD_TOKEN", token, 1);
    pid_t parent = getpid();
    if ((locald_pid = fork()) < 0) return -1;
    if (locald_pid > 0) return 0;
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    if (getppid() != parent) _exit(0);
#ifdef SYS_close_range
    if (syscall(SYS_close_range, 3u, ~0u, 0u) != 0)
#endif
    {
        long mx = sysconf(_SC_OPEN_MAX);
        for (int fd = 3; fd < (mx > 0 && mx <= 4096 ? (int)mx : 4096); ++fd) close(fd);
    }
    static const char *const keep[] = { "HOME", "PATH", "TMPDIR", "USER", "LANG", "XDG_RUNTIME_DIR", "XDG_DATA_HOME", "XDG_DATA_DIRS", "XDG_CONFIG_HOME", "XDG_CONFIG_DIRS", "XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP", "XDG_SESSION_TYPE", "BROWSER", "HF_HUB_CACHE", "ORB_STATE_DIR", "ORB_SIGNER_BIN", "ORB_APPROVAL_KEY_PATH", "SSL_CERT_FILE", "SSL_CERT_DIR", "NIX_SSL_CERT_FILE", "DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY", "ORB_VOICE_FAKE", "ORB_VOICE_WORKER", "ORB_VOICE_PYTHON", "ORB_VOICE_MODEL_DIR", "ORB_VOICE_SOCKET", "VOICED_SOCKET", "VOICED_HOME", "VOICED_COHERE_LIB", "VK_ICD_FILENAMES", "VK_DRIVER_FILES" };
    enum { KEEP_N = sizeof(keep) / sizeof(keep[0]) };
    static char kv[KEEP_N][32768];
    char pkv[40], ppkv[40], tkv[128], *envp[KEEP_N + 4];
    size_t n = 0;
    snprintf(pkv, sizeof pkv, "ORB_LOCALD_PORT=%u", port), envp[n++] = pkv;
    snprintf(ppkv, sizeof ppkv, "ORB_PARENT_PID=%ld", (long)parent), envp[n++] = ppkv;
    snprintf(tkv, sizeof tkv, "ORB_LOCALD_TOKEN=%s", token), envp[n++] = tkv;
    for (size_t i = 0; i < KEEP_N; ++i) {
        const char *v = getenv(keep[i]);
        if (v && (size_t)snprintf(kv[i], sizeof kv[i], "%s=%s", keep[i], v) < sizeof kv[i]) envp[n++] = kv[i];
    }
    envp[n] = NULL;
    execle(bin, bin, (char *)NULL, envp);
    _exit(127);
}

void orb_locald_stop(void) {
    if (locald_pid > 0) kill(locald_pid, SIGTERM), waitpid(locald_pid, NULL, 0), locald_pid = -1;
}
