/* Wayland clipboard bridge for orb-webview-host: hooks WPEClipboard::changed to push local copies
 * to `wl-copy`, and pulls external Wayland clipboard text via `wl-paste` on focus-in. When
 * WAYLAND_DISPLAY is unset (headless tests), WPEClipboard's own in-process storage works unchanged. */
#include "host.h"
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static WPEClipboard *host_cb;
static void (*orig_changed)(WPEClipboard *, GPtrArray *, gboolean, WPEClipboardContent *);
static char *last_pushed;
static int syncing;

static void write_all(int fd, const char *p, size_t n) {
    while (n > 0) {
        ssize_t w = write(fd, p, n);
        if (w < 0) {
            if (errno == EINTR) continue;
            break;
        }
        p += w, n -= (size_t)w;
    }
}

static void push_wayland_text(const char *txt, size_t len) {
    if (!txt || !len || !getenv("WAYLAND_DISPLAY")) return;
    char *argv[] = {"wl-copy", NULL};
    GPid pid = 0;
    int in_fd = -1;
    if (!g_spawn_async_with_pipes(NULL, argv, NULL,
                                  G_SPAWN_SEARCH_PATH | G_SPAWN_STDOUT_TO_DEV_NULL | G_SPAWN_STDERR_TO_DEV_NULL,
                                  NULL, NULL, &pid, &in_fd, NULL, NULL, NULL))
        return;
    write_all(in_fd, txt, len);
    close(in_fd);
    g_spawn_close_pid(pid);
    g_free(last_pushed);
    last_pushed = g_strndup(txt, len);
}

static void on_clipboard_changed(WPEClipboard *cb, GPtrArray *formats, gboolean is_local, WPEClipboardContent *content) {
    if (orig_changed) orig_changed(cb, formats, is_local, content);
    if (!is_local || !content || syncing) return;
    const char *txt = wpe_clipboard_content_get_text(content);
    if (txt && *txt) {
        push_wayland_text(txt, strlen(txt));
        return;
    }
    GBytes *b = wpe_clipboard_content_get_bytes(content, "text/plain;charset=utf-8");
    if (!b) b = wpe_clipboard_content_get_bytes(content, "text/plain");
    if (b) {
        gsize len = 0;
        const char *p = g_bytes_get_data(b, &len);
        if (p && len) push_wayland_text(p, (size_t)len);
    }
}

void orb_clipboard_init(WPEDisplay *display) {
    WPEClipboardClass *cklass = g_type_class_ref(WPE_TYPE_CLIPBOARD);
    if (!orig_changed) {
        orig_changed = cklass->changed;
        cklass->changed = on_clipboard_changed;
    }
    host_cb = wpe_display_get_clipboard(display);
}

void orb_clipboard_sync(void) {
    if (!host_cb || !getenv("WAYLAND_DISPLAY")) return;
    char *argv[] = {"wl-paste", "--no-newline", "--type", "text/plain;charset=utf-8", NULL};
    GPid pid = 0;
    int out_fd = -1;
    if (!g_spawn_async_with_pipes(NULL, argv, NULL,
                                  G_SPAWN_SEARCH_PATH | G_SPAWN_DO_NOT_REAP_CHILD | G_SPAWN_STDERR_TO_DEV_NULL,
                                  NULL, NULL, &pid, NULL, &out_fd, NULL, NULL))
        return;
    GString *buf = g_string_new(NULL);
    char tmp[4096];
    int timed_out = 0;
    while (buf->len < (1 << 20)) {
        struct pollfd pfd = {out_fd, POLLIN, 0};
        int pr = poll(&pfd, 1, 150);
        if (pr <= 0) {
            if (pr == 0) timed_out = 1;
            break;
        }
        ssize_t r = read(out_fd, tmp, sizeof tmp);
        if (r <= 0) break;
        g_string_append_len(buf, tmp, r);
    }
    close(out_fd);
    if (timed_out) kill(pid, SIGKILL);
    int st = 0;
    waitpid(pid, &st, 0);
    g_spawn_close_pid(pid);
    if (!timed_out && WIFEXITED(st) && WEXITSTATUS(st) == 0 && buf->len > 0 &&
        (!last_pushed || strcmp(last_pushed, buf->str) != 0)) {
        WPEClipboardContent *c = wpe_clipboard_content_new();
        wpe_clipboard_content_set_text(c, buf->str);
        syncing = 1;
        wpe_clipboard_set_content(host_cb, c);
        syncing = 0;
        wpe_clipboard_content_unref(c);
        g_free(last_pushed);
        last_pushed = g_strdup(buf->str);
    }
    g_string_free(buf, TRUE);
}
