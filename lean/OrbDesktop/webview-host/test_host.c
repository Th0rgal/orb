/* End-to-end test of orb-webview-host through the LeanUI client (lean_ui_webview_ipc.c), with
 * no compositor: load a page, read pixels, JS round trips, click, type, resize.
 *   ORB_WEBVIEW_HOST=/path/orb-webview-host test-webview-host [out.ppm] */
#define _GNU_SOURCE
#include "lean_ui_webview_ipc.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static char inbox[4096];
static int failures;

static void on_msg(void *ctx, const char *msg, size_t n) {
    (void)ctx;
    size_t len = strlen(inbox);
    if (len + n + 2 < sizeof inbox) {
        memcpy(inbox + len, msg, n);
        inbox[len + n] = '\n';
        inbox[len + n + 1] = '\0';
    }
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
static uint32_t fw, fh, frames;

/* Pumps until the page has posted a message containing `needle`. Frames are consumed meanwhile,
 * as LeanUI's loop does: WebKit holds rendering, and the input events it dispatches with
 * rendering updates, until the previous frame is acknowledged. */
static int wait_msg(LeanUiWvHost *h, const char *needle, double timeout) {
    for (double end = now_s() + timeout; now_s() < end;) {
        if (strstr(inbox, needle)) return 1;
        if (lean_ui_wvh_pump(h, 50, on_msg, NULL) < 0) return 0;
        frames += lean_ui_wvh_take_frame(h, &rgba, &cap, &fw, &fh);
    }
    if (strstr(inbox, needle)) return 1;
    printf("     waited for %s; %u frames so far; inbox: %s\n", needle, frames, inbox);
    return 0;
}

/* Pumps until a frame of the given size arrives whose pixel (x, y) is close to `want` (RGB). */
static int wait_frame(LeanUiWvHost *h, uint32_t w, uint32_t ht, uint32_t x, uint32_t y, const uint8_t want[3], double timeout) {
    for (double end = now_s() + timeout; now_s() < end;) {
        if (lean_ui_wvh_pump(h, 50, on_msg, NULL) < 0) return 0;
        if (!lean_ui_wvh_take_frame(h, &rgba, &cap, &fw, &fh)) continue;
        frames++;
        if (fw != w || fh != ht) continue;
        const uint8_t *p = rgba + ((size_t)y * fw + x) * 4;
        if (abs(p[0] - want[0]) < 8 && abs(p[1] - want[1]) < 8 && abs(p[2] - want[2]) < 8) return 1;
    }
    const uint8_t *p = rgba && x < fw && y < fh ? rgba + ((size_t)y * fw + x) * 4 : NULL;
    printf("     no match after %u frames; last %ux%u, pixel %d,%d,%d\n", frames, fw, fh, p ? p[0] : -1, p ? p[1] : -1, p ? p[2] : -1);
    return 0;
}

static void input(LeanUiWvHost *h, uint32_t kind, int32_t a, int32_t b, uint32_t c) {
    uint32_t ev[5] = {kind, (uint32_t)a, (uint32_t)b, c, 0};
    lean_ui_wvh_send(h, ORB_WV_INPUT, ev, sizeof ev, NULL, 0);
}

static const char *page =
    "<!doctype html><html><body style='margin:0;background:#ff0000'>"
    "<div id=box style='position:absolute;left:0;top:0;width:100px;height:100px;background:#0000ff'></div>"
    "<input id=t style='position:absolute;left:150px;top:20px;width:100px;height:24px'>"
    "<span id=txt style='font:16px sans-serif'>hello</span>"
    "<script>const post = m => window.webkit.messageHandlers.orbNative.postMessage(m);"
    "window.__orbReceive = m => post('echo:' + m);"
    "document.getElementById('box').addEventListener('click', e => post('click:' + e.clientX + ',' + e.clientY));"
    "document.getElementById('t').addEventListener('input', e => post('typed:' + e.target.value));"
    "document.getElementById('t').addEventListener('focus', () => post('focused'));"
    "document.addEventListener('keydown', e => post('kd:' + e.key));"
    "document.addEventListener('mousedown', e => post('md:' + e.clientX + ',' + e.clientY + ',' + e.target.id + ',' + e.button));"
    "post('ready');</script></body></html>";

int main(int argc, char **argv) {
    const uint8_t red[3] = {255, 0, 0}, blue[3] = {0, 0, 255}, green[3] = {0, 128, 0};
    double t0 = now_s();
    LeanUiWvHost *h = lean_ui_wvh_spawn(320, 200, 120);
    check(h != NULL, "host spawned and said hello");
    if (!h) return 1;
    printf("     spawn %.0f ms\n", (now_s() - t0) * 1000);

    t0 = now_s();
    lean_ui_wvh_send(h, ORB_WV_LOAD_HTML, page, strlen(page), NULL, 0);
    check(wait_msg(h, "ready\n", 30), "page loaded and posted through orbNative");
    check(wait_frame(h, 320, 200, 300, 180, red, 30), "first frame: 320x200, red background");
    const uint8_t *px = rgba + ((size_t)50 * fw + 50) * 4;
    check(fw == 320 && px[0] < 8 && px[1] < 8 && px[2] > 247, "same frame: blue box at (50, 50)");
    printf("     first frame %.0f ms\n", (now_s() - t0) * 1000);

    int ok = 0;
    char *r = lean_ui_wvh_eval(h, "const s = document.getElementById('txt').getBoundingClientRect(); s.width + 'x' + s.height", 10000, &ok, on_msg, NULL);
    double tw = 0, th = 0;
    check(ok && r && sscanf(r, "%lfx%lf", &tw, &th) == 2 && tw > 20 && th > 10, "fonts load: 'hello' at 16px has real metrics");
    printf("     'hello' box %s\n", r ? r : "(none)");
    free(r);
    r = lean_ui_wvh_eval(h, "(() => { const o = {}; const sp = document.getElementById('txt');"
        "for (const f of ['sans-serif', 'DejaVu Sans', 'monospace', 'serif']) { sp.style.fontFamily = f;"
        "const b = sp.getBoundingClientRect(); o[f] = [b.width, b.height]; }"
        "const c = document.createElement('canvas').getContext('2d'); c.font = '16px sans-serif';"
        "const m = c.measureText('hello'); o.canvas = [m.width, m.fontBoundingBoxAscent, m.fontBoundingBoxDescent, m.actualBoundingBoxAscent];"
        "o.lh = getComputedStyle(sp).lineHeight; o.fonts = document.fonts.check('16px sans-serif'); return JSON.stringify(o); })()",
        10000, &ok, on_msg, NULL);
    printf("     font metrics %s\n", r ? r : "(none)");
    free(r);
    r = lean_ui_wvh_eval(h, "6 * 7", 10000, &ok, on_msg, NULL);
    check(ok && r && !strcmp(r, "42"), "eval 6 * 7 = 42");
    free(r);
    r = lean_ui_wvh_eval(h, "throw new Error('boom')", 10000, &ok, on_msg, NULL);
    check(!ok && r && strstr(r, "boom"), "eval error is reported");
    free(r);

    lean_ui_wvh_send(h, ORB_WV_POST_MESSAGE, "ping", 4, NULL, 0);
    check(wait_msg(h, "echo:ping\n", 10), "postMessage reaches window.__orbReceive");

    input(h, ORB_WV_IN_MOVE, 40, 30, 0);
    input(h, ORB_WV_IN_BUTTON, 40, 30, 0x110 | 0x10000);
    input(h, ORB_WV_IN_BUTTON, 40, 30, 0x110);
    check(wait_msg(h, "click:40,30\n", 10), "click lands at the right coordinates");

    input(h, ORB_WV_IN_MOVE, 200, 30, 0);
    input(h, ORB_WV_IN_BUTTON, 200, 30, 0x110 | 0x10000);
    input(h, ORB_WV_IN_BUTTON, 200, 30, 0x110);
    if (!wait_msg(h, "focused\n", 10)) {
        r = lean_ui_wvh_eval(h, "const r = document.getElementById('t').getBoundingClientRect(); "
                                "(document.elementFromPoint(200, 30) || {}).id + ' ' + JSON.stringify(r) + ' hasFocus=' + document.hasFocus()",
                             5000, &ok, on_msg, NULL);
        printf("     at (200,30): %s\n", r ? r : "(none)");
        free(r);
        check(0, "clicking the input focuses it");
    } else check(1, "clicking the input focuses it");
    const int keys[] = {35, 18, 38, 38, 24}; /* evdev h e l l o */
    for (int i = 0; i < 5; i++) input(h, ORB_WV_IN_KEY, keys[i], 1, 0), input(h, ORB_WV_IN_KEY, keys[i], 0, 0);
    if (!wait_msg(h, "typed:hello\n", 10)) {
        r = lean_ui_wvh_eval(h, "document.activeElement.id + '|' + document.getElementById('t').value", 5000, &ok, on_msg, NULL);
        printf("     focus|value: %s\n", r ? r : "(none)");
        free(r);
        check(0, "typing reaches the focused input");
    } else check(1, "typing reaches the focused input");

    r = lean_ui_wvh_eval(h, "document.body.style.background = '#008000'; 'ok'", 10000, &ok, on_msg, NULL);
    free(r);
    uint32_t size[3] = {160, 100, 120};
    lean_ui_wvh_send(h, ORB_WV_RESIZE, size, sizeof size, NULL, 0);
    check(wait_frame(h, 160, 100, 150, 90, green, 10), "resize to 160x100 repaints, new background");

    uint32_t hidpi[3] = {320, 200, 240};
    lean_ui_wvh_send(h, ORB_WV_RESIZE, hidpi, sizeof hidpi, NULL, 0);
    check(wait_frame(h, 320, 200, 150, 150, blue, 10), "scale 2: 320x200 buffer, 100px box covers 200 px");

    if (argc > 1 && rgba) {
        FILE *f = fopen(argv[1], "wb");
        if (f) {
            fprintf(f, "P6\n%u %u\n255\n", fw, fh);
            for (size_t i = 0; i < (size_t)fw * fh; i++) fwrite(rgba + i * 4, 1, 3, f);
            fclose(f);
        }
    }
    lean_ui_wvh_close(h);
    printf("%s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}
