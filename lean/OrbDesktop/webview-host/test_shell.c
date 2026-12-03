/* Shell mode of orb-webview-host (host_shell.c): the web UI is served from ORB_UI_ROOT on
 * tauri://localhost with the Tauri bridge injected, the directory is confined, navigation stays on
 * the shell's origins, and a missing or malformed token refuses to start.
 *   ORB_WEBVIEW_HOST=/path/orb-webview-host test-webview-shell */
#define _GNU_SOURCE
#include "lean_ui_webview_ipc.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static char inbox[4096];
static int failures;

static void on_msg(void *ctx, const char *msg, size_t n) {
    (void)ctx;
    size_t len = strlen(inbox);
    if (len + n + 2 < sizeof inbox) memcpy(inbox + len, msg, n), inbox[len + n] = '\n', inbox[len + n + 1] = '\0';
}

static double now_s(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

static void check(int ok, const char *what) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) failures++;
}

static uint8_t *rgba;
static size_t cap;
static uint32_t fw, fh;

static int wait_msg(LeanUiWvHost *h, const char *needle, double timeout) {
    for (double end = now_s() + timeout; now_s() < end;) {
        if (strstr(inbox, needle)) return 1;
        if (lean_ui_wvh_pump(h, 50, on_msg, NULL) < 0) return 0;
        lean_ui_wvh_take_frame(h, &rgba, &cap, &fw, &fh); /* keep WebKit rendering */
    }
    if (strstr(inbox, needle)) return 1;
    printf("     waited for %s; inbox: %s\n", needle, inbox);
    return 0;
}

static char *eval(LeanUiWvHost *h, const char *js) {
    int ok = 0;
    char *r = lean_ui_wvh_eval(h, js, 10000, &ok, on_msg, NULL);
    if (r && !ok) printf("     eval error: %s\n", r);
    return r;
}

static void write_file(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    if (f) fputs(text, f), fclose(f);
}

int main(void) {
    char root[] = "/tmp/orb-shell-XXXXXX", path[512];
    if (!mkdtemp(root)) return 1;
    snprintf(path, sizeof path, "%s/ui", root);
    mkdir(path, 0700);
    snprintf(path, sizeof path, "%s/ui/index.html", root);
    write_file(path, "<!doctype html><html><body><script>"
                     "window.webkit.messageHandlers.orbNative.postMessage('bridge:' + typeof window.__TAURI__.core.invoke"
                     " + ':' + location.href)</script></body></html>");
    snprintf(path, sizeof path, "%s/secret.txt", root);
    write_file(path, "outside the UI root");
    char link[512];
    snprintf(link, sizeof link, "%s/ui/leak.txt", root);
    if (symlink(path, link)) perror("symlink");
    snprintf(path, sizeof path, "%s/ui", root);

    setenv("ORB_UI_ROOT", "/nonexistent/orb-ui", 1);
    setenv("ORB_LOCALD_PORT", "41234", 1);
    setenv("ORB_LOCALD_TOKEN", "0123456789abcdef0123456789abcdef0123456789abcdef", 1);
    LeanUiWvHost *noroot = lean_ui_wvh_spawn(320, 200, 120, 0);
    check(noroot == NULL, "an unusable UI root refuses to start");
    lean_ui_wvh_close(noroot);
    setenv("ORB_UI_ROOT", path, 1);
    setenv("ORB_LOCALD_TOKEN", "short", 1);
    LeanUiWvHost *bad = lean_ui_wvh_spawn(320, 200, 120, 0);
    check(bad == NULL, "a malformed token refuses to start");
    lean_ui_wvh_close(bad);

    setenv("ORB_LOCALD_TOKEN", "0123456789abcdef0123456789abcdef0123456789abcdef", 1);
    LeanUiWvHost *h = lean_ui_wvh_spawn(320, 200, 120, 0);
    check(h != NULL, "host started in shell mode");
    if (!h) return 1;
    rgba = malloc(cap = 320 * 200 * 4);
    const char *start = "tauri://localhost/";
    lean_ui_wvh_send(h, ORB_WV_LOAD_URI, start, strlen(start), NULL, 0);
    check(wait_msg(h, "bridge:function:tauri://localhost/", 30), "index.html served on tauri://localhost with the bridge");

    char *r = eval(h, "window.__ORB_NATIVE_CHROME__ === true && typeof window.__ORB_PINCH__ === 'function' ? 'yes' : 'no'");
    check(r && !strcmp(r, "yes"), "native-chrome prelude and pinch hook injected");
    free(r);
    /* A symlink inside the root must not reach a file outside it. */
    /* Promises come back through orbNative: eval returns only synchronous values. */
    r = eval(h, "const post = m => window.webkit.messageHandlers.orbNative.postMessage(m);"
                "fetch('tauri://localhost/leak.txt').then(r => r.text()).then(t => post('leak:' + (t.includes('outside') ? 'leaked' : 'blocked')), () => post('leak:blocked')); 'sent'");
    free(r);
    check(wait_msg(h, "leak:blocked\n", 10), "a symlink out of the UI root is not served");
    r = eval(h, "location.href = 'https://example.com/'; 'sent'");
    free(r);
    for (double end = now_s() + 2; now_s() < end;) lean_ui_wvh_pump(h, 50, on_msg, NULL);
    r = eval(h, "location.href");
    check(r && !strncmp(r, "tauri://localhost/", 18), "navigation to another origin is refused");
    free(r);
    /* Neither another loopback port nor a local file gets the top frame (and with it the bridge). */
    const char *elsewhere[] = {"http://127.0.0.1:8000/", "file:///etc/hostname"};
    for (int i = 0; i < 2; i++) {
        char js[128];
        snprintf(js, sizeof js, "location.href = '%s'; 'sent'", elsewhere[i]);
        free(eval(h, js));
        for (double end = now_s() + 2; now_s() < end;) lean_ui_wvh_pump(h, 50, on_msg, NULL);
        r = eval(h, "location.href");
        check(r && !strncmp(r, "tauri://localhost/", 18), i ? "a file:// navigation is refused" : "another loopback port is refused");
        free(r);
    }

    /* The same root on orb://localhost, the other scheme (cross-scheme fetches are CORS-blocked). */
    const char *orb = "orb://localhost/";
    lean_ui_wvh_send(h, ORB_WV_LOAD_URI, orb, strlen(orb), NULL, 0);
    check(wait_msg(h, "bridge:function:orb://localhost/", 30), "orb://localhost serves the same root with the bridge");

    lean_ui_wvh_close(h);
    unlink(link);
    printf("%s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}
