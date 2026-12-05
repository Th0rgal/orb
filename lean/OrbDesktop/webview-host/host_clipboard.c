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

static GByteArray *run_wl_paste(char **argv, size_t max_bytes, int timeout_ms) {
    GPid pid = 0;
    int out_fd = -1;
    if (!g_spawn_async_with_pipes(NULL, argv, NULL,
                                  G_SPAWN_SEARCH_PATH | G_SPAWN_DO_NOT_REAP_CHILD | G_SPAWN_STDERR_TO_DEV_NULL,
                                  NULL, NULL, &pid, NULL, &out_fd, NULL, NULL))
        return NULL;
    GByteArray *buf = g_byte_array_new();
    guint8 tmp[8192];
    int timed_out = 0;
    while (buf->len < max_bytes) {
        struct pollfd pfd = {out_fd, POLLIN, 0};
        int pr = poll(&pfd, 1, timeout_ms);
        if (pr <= 0) { if (pr == 0) timed_out = 1; break; }
        ssize_t r = read(out_fd, tmp, sizeof tmp);
        if (r <= 0) break;
        g_byte_array_append(buf, tmp, (guint)r);
    }
    close(out_fd);
    if (timed_out) kill(pid, SIGKILL);
    int st = 0;
    waitpid(pid, &st, 0);
    g_spawn_close_pid(pid);
    if (timed_out || !WIFEXITED(st) || WEXITSTATUS(st) != 0 || buf->len == 0) {
        g_byte_array_free(buf, TRUE);
        return NULL;
    }
    return buf;
}

static const char *pick_image_mime(const char *types, size_t len) {
    static const char *const mimes[] = {"image/png", "image/jpeg", "image/webp", "image/gif", NULL};
    for (int i = 0; mimes[i]; i++) {
        size_t mlen = strlen(mimes[i]);
        const char *p = types, *end = types + len;
        while (p < end) {
            const char *nl = memchr(p, '\n', (size_t)(end - p));
            size_t llen = nl ? (size_t)(nl - p) : (size_t)(end - p);
            if (llen == mlen && memcmp(p, mimes[i], mlen) == 0) return mimes[i];
            if (!nl) break;
            p = nl + 1;
        }
    }
    return NULL;
}

void orb_clipboard_sync(void) {
    if (!host_cb || !getenv("WAYLAND_DISPLAY")) return;
    char *list_argv[] = {"wl-paste", "--list-types", NULL};
    GByteArray *types = run_wl_paste(list_argv, 16384, 150);
    const char *img_mime = types ? pick_image_mime((const char *)types->data, types->len) : NULL;
    if (img_mime) {
        char *img_argv[] = {"wl-paste", "--type", (char *)img_mime, NULL};
        GByteArray *img = run_wl_paste(img_argv, 16u << 20, 400);
        if (types) g_byte_array_free(types, TRUE);
        if (!img) return;
        GBytes *gb = g_byte_array_free_to_bytes(img);
        WPEClipboardContent *c = wpe_clipboard_content_new();
        wpe_clipboard_content_set_bytes(c, img_mime, gb);
        syncing = 1;
        wpe_clipboard_set_content(host_cb, c);
        syncing = 0;
        wpe_clipboard_content_unref(c);
        g_bytes_unref(gb);
        g_clear_pointer(&last_pushed, g_free);
        return;
    }
    if (types) g_byte_array_free(types, TRUE);
    char *argv[] = {"wl-paste", "--no-newline", "--type", "text/plain;charset=utf-8", NULL};
    GByteArray *buf = run_wl_paste(argv, 1u << 20, 150);
    if (!buf) return;
    guint8 nul = 0;
    g_byte_array_append(buf, &nul, 1);
    const char *str = (const char *)buf->data;
    if (!last_pushed || strcmp(last_pushed, str) != 0) {
        WPEClipboardContent *c = wpe_clipboard_content_new();
        wpe_clipboard_content_set_text(c, str);
        syncing = 1;
        wpe_clipboard_set_content(host_cb, c);
        syncing = 0;
        wpe_clipboard_content_unref(c);
        g_free(last_pushed);
        last_pushed = g_strdup(str);
    }
    g_byte_array_free(buf, TRUE);
}
