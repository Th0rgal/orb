/* End-to-end test of orb-webview-host through the LeanUI client (lean_ui_webview_ipc.c), with
 * no compositor: load a page, read pixels, JS round trips, click, type, resize.
 *   ORB_WEBVIEW_HOST=/path/orb-webview-host test-webview-host [out.ppm] */
#define _GNU_SOURCE
#include "lean_ui_webview_ipc.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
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
static uint32_t fw, fh, frames, dmabuf_frames, opaque_frames;

/* Takes the newest frame of either kind into rgba/fw/fh. A LINEAR DMA-BUF is read through mmap; a
 * tiled one (real GPUs) only reports its size. Like LeanUI, a DMA-BUF is released late: only once
 * the next one arrives, so WebKit must keep rendering on FRAME_SHOWN alone. */
static int take_any(LeanUiWvHost *h) {
    static uint32_t held;
    LeanUiWvFrame f;
    if (lean_ui_wvh_take_frame(h, &rgba, &cap, &fw, &fh)) return frames++, 1;
    if (!lean_ui_wvh_take_dmabuf(h, &f)) return 0;
    lean_ui_wvh_release_id(h, held), held = f.dmabuf.id, frames++, dmabuf_frames++;
    fw = f.dmabuf.width, fh = f.dmabuf.height;
    size_t row = (size_t)fw * 4, size = (size_t)f.dmabuf.strides[0] * fh + f.dmabuf.offsets[0];
    const uint8_t *src = (f.dmabuf.modifier_lo | f.dmabuf.modifier_hi) ? MAP_FAILED
        : mmap(NULL, size, PROT_READ, MAP_SHARED, f.fds[0], 0);
    uint8_t *grown = row * fh > cap ? realloc(rgba, row * fh) : rgba;
    if (grown) rgba = grown, cap = row * fh > cap ? row * fh : cap;
    if (src == MAP_FAILED || !grown) {
        if (src != MAP_FAILED) munmap((void *)src, size);
        opaque_frames++;
        return 1;
    }
    for (uint32_t y = 0; y < fh; y++)
        for (uint32_t x = 0; x < fw; x++) {
            const uint8_t *q = src + f.dmabuf.offsets[0] + (size_t)y * f.dmabuf.strides[0] + x * 4;
            uint8_t *d = rgba + (size_t)y * row + x * 4;
            d[0] = q[2], d[1] = q[1], d[2] = q[0], d[3] = q[3];
        }
    munmap((void *)src, size);
    return 1;
}

/* Pumps until the page has posted a message containing `needle`. Frames are consumed meanwhile,
 * as LeanUI's loop does: WebKit holds rendering, and the input events it dispatches with
 * rendering updates, until the previous frame is acknowledged. */
static int wait_msg(LeanUiWvHost *h, const char *needle, double timeout) {
    for (double end = now_s() + timeout; now_s() < end;) {
        if (strstr(inbox, needle)) return 1;
        if (lean_ui_wvh_pump(h, 50, on_msg, NULL) < 0) return 0;
        take_any(h);
    }
    if (strstr(inbox, needle)) return 1;
    printf("     waited for %s; %u frames so far; inbox: %s\n", needle, frames, inbox);
    return 0;
}

/* Pumps until a frame of the given size arrives whose pixel (x, y) is close to `want` (RGB). */
static int wait_frame(LeanUiWvHost *h, uint32_t w, uint32_t ht, uint32_t x, uint32_t y, const uint8_t want[3], double timeout) {
    for (double end = now_s() + timeout; now_s() < end;) {
        if (lean_ui_wvh_pump(h, 50, on_msg, NULL) < 0) return 0;
        if (!take_any(h)) continue;
        if (fw != w || fh != ht) continue;
        if (opaque_frames) return 1; /* tiled DMA-BUF: size only */
        const uint8_t *p = rgba + ((size_t)y * fw + x) * 4;
        if (abs(p[0] - want[0]) < 8 && abs(p[1] - want[1]) < 8 && abs(p[2] - want[2]) < 8) return 1;
    }
    const uint8_t *p = rgba && x < fw && y < fh ? rgba + ((size_t)y * fw + x) * 4 : NULL;
    printf("     no match after %u frames; last %ux%u, pixel %d,%d,%d\n", frames, fw, fh, p ? p[0] : -1, p ? p[1] : -1, p ? p[2] : -1);
    return 0;
}

static void input_text(LeanUiWvHost *h, uint32_t kind, int32_t a, int32_t b, uint32_t c, const char *text) {
    uint32_t ev[5] = {kind, (uint32_t)a, (uint32_t)b, c, 0};
    lean_ui_wvh_send(h, ORB_WV_INPUT, ev, sizeof ev, text, text ? strlen(text) : 0);
}
#define input(h, kind, a, b, c) input_text(h, kind, a, b, c, NULL)

static const char *page =
    "<!doctype html><html><body style='margin:0;background:#ff0000'>"
    "<div id=box style='position:absolute;left:0;top:0;width:100px;height:100px;background:#0000ff;cursor:pointer'></div>"
    "<input id=t style='position:absolute;left:150px;top:20px;width:100px;height:24px'>"
    "<span id=txt style='position:absolute;left:150px;top:60px;font:16px sans-serif'>hello</span>"
    "<script>const post = m => window.webkit.messageHandlers.orbNative.postMessage(m);"
    "window.__orbReceive = m => post('echo:' + m);"
    "document.getElementById('box').addEventListener('click', e => post('click:' + e.clientX + ',' + e.clientY));"
    "document.getElementById('box').addEventListener('dblclick', e => post('dblclick:' + e.detail));"
    "document.getElementById('t').addEventListener('input', e => post('typed:' + e.target.value));"
    "document.getElementById('t').addEventListener('focus', () => post('focused'));"
    "document.addEventListener('keydown', e => post('kd:' + e.key));"
    "document.addEventListener('mousedown', e => post('md:' + e.clientX + ',' + e.clientY + ',' + e.target.id + ',' + e.button));"
    "post('ready');</script></body></html>";

int main(int argc, char **argv) {
    const uint8_t red[3] = {255, 0, 0}, blue[3] = {0, 0, 255}, green[3] = {0, 128, 0};
    setenv("ORB_COLOR_SCHEME", "dark", 0);
    double t0 = now_s();
    if (!(rgba = malloc(cap = 320 * 200 * 4))) return 1;
    /* Ask for DMA-BUFs: WebKit sends them when it renders on a GPU, SHM (copied) otherwise. */
    LeanUiWvHost *h = lean_ui_wvh_spawn(320, 200, 120, ORB_WV_CAP_DMABUF);
    check(h != NULL, "host spawned and said hello");
    if (!h) return 1;
    printf("     spawn %.0f ms\n", (now_s() - t0) * 1000);

    t0 = now_s();
    lean_ui_wvh_send(h, ORB_WV_LOAD_HTML, page, strlen(page), NULL, 0);
    check(wait_msg(h, "ready\n", 30), "page loaded and posted through orbNative");
    check(wait_msg(h, "{\"command\":\"__leanui_loaded\"}", 10), "host emits __leanui_loaded on WEBKIT_LOAD_FINISHED");
    check(wait_frame(h, 320, 200, 300, 180, red, 30), "first frame: 320x200, red background");
    const uint8_t *px = rgba + ((size_t)50 * fw + 50) * 4;
    check(opaque_frames || (fw == 320 && px[0] < 8 && px[1] < 8 && px[2] > 247), "same frame: blue box at (50, 50)");
    printf("     first frame %.0f ms\n", (now_s() - t0) * 1000);

    int ok = 0;
    char *r = lean_ui_wvh_eval(h, "const s = document.getElementById('txt').getBoundingClientRect(); s.width + 'x' + s.height", 10000, &ok, on_msg, NULL);
    double tw = 0, th = 0;
    check(ok && r && sscanf(r, "%lfx%lf", &tw, &th) == 2 && tw > 20 && th > 10, "fonts load: 'hello' at 16px has real metrics");
    printf("     'hello' box %s\n", r ? r : "(none)");
    free(r);
    r = lean_ui_wvh_eval(h, "6 * 7", 10000, &ok, on_msg, NULL);
    check(ok && r && !strcmp(r, "42"), "eval 6 * 7 = 42");
    free(r);
    r = lean_ui_wvh_eval(h, "matchMedia('(prefers-color-scheme: dark)').matches + ',' + matchMedia('(prefers-color-scheme: light)').matches", 10000, &ok, on_msg, NULL);
    check(ok && r && !strcmp(r, "true,false"), "WPE_SETTING_DARK_MODE drives prefers-color-scheme: dark");
    free(r);
    r = lean_ui_wvh_eval(h, "throw new Error('boom')", 10000, &ok, on_msg, NULL);
    check(!ok && r && strstr(r, "boom"), "eval error is reported");
    free(r);

    lean_ui_wvh_send(h, ORB_WV_POST_MESSAGE, "ping", 4, NULL, 0);
    check(wait_msg(h, "echo:ping\n", 10), "postMessage reaches window.__orbReceive");

    input(h, ORB_WV_IN_MOVE, 40, 30, 0);
    input(h, ORB_WV_IN_BUTTON, 40, 30, 0x110 | 0x10000);
    input(h, ORB_WV_IN_MOVE, 42, 31, 0); /* clickpad press wobble */
    input(h, ORB_WV_IN_BUTTON, 42, 31, 0x110);
    check(wait_msg(h, "click:40,30\n", 10), "click lands at the right coordinates");
    check(wait_msg(h, "\"__leanui_cursor\",\"args\":\"pointer\"", 5), "the page's CSS cursor reaches LeanUI");
    input(h, ORB_WV_IN_MOVE, 48, 33, 0); /* 8 px clickpad drift between double-click presses */
    input(h, ORB_WV_IN_BUTTON, 48, 33, 0x110 | 0x10000);
    input(h, ORB_WV_IN_MOVE, 49, 34, 0);
    input(h, ORB_WV_IN_BUTTON, 49, 34, 0x110);
    check(wait_msg(h, "dblclick:2\n", 5), "clickpad double-click with drift fires DOM dblclick");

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
    /* IME: focus turns text-input on in LeanUI; a commit replaces the composition; deletions count bytes. */
    check(strstr(inbox, "\"__leanui_ime\",\"args\":{\"focus\":1") != NULL, "the focused input asks LeanUI for the IME");
    input_text(h, ORB_WV_IN_IME_PREEDIT, 2, 2, 0, "ni");
    input_text(h, ORB_WV_IN_IME_COMMIT, 0, 0, 0, "\xe4\xbd\xa0\xe5\xa5\xbd"); /* 你好 */
    input_text(h, ORB_WV_IN_IME_PREEDIT, 0, 0, 0, "");
    check(wait_msg(h, "typed:hello\xe4\xbd\xa0\xe5\xa5\xbd\n", 10), "an IME commit replaces its composition");
    input_text(h, ORB_WV_IN_IME_COMMIT, 3, 0, 0, "");
    check(wait_msg(h, "typed:hello\xe4\xbd\xa0\n", 10), "an IME deletion of 3 bytes removes one character");

    /* Drag-select #txt ("hello") and copy with Ctrl+C, then paste into #t with Ctrl+V. */
    r = lean_ui_wvh_eval(h, "const _r = document.getElementById('txt').getBoundingClientRect(); "
                            "Math.round(_r.left) + ',' + Math.round(_r.right) + ',' + Math.round(_r.top + _r.height/2)",
                         5000, &ok, on_msg, NULL);
    int tx0 = 0, tx1 = 0, ty = 0;
    if (r) sscanf(r, "%d,%d,%d", &tx0, &tx1, &ty);
    free(r);
    input(h, ORB_WV_IN_MOVE, tx0 + 2, ty, 0);
    input(h, ORB_WV_IN_BUTTON, tx0 + 2, ty, 0x110 | 0x10000);
    for (double end = now_s() + 0.05; now_s() < end;) lean_ui_wvh_pump(h, 10, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_MOVE, tx0 + 15, ty, 0);
    for (double end = now_s() + 0.05; now_s() < end;) lean_ui_wvh_pump(h, 10, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_MOVE, tx1 - 2, ty, 0);
    for (double end = now_s() + 0.05; now_s() < end;) lean_ui_wvh_pump(h, 10, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_BUTTON, tx1 - 2, ty, 0x110);
    for (double end = now_s() + 0.1; now_s() < end;) lean_ui_wvh_pump(h, 10, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "window.getSelection().toString()", 5000, &ok, on_msg, NULL);
    check(ok && r && !strcmp(r, "hello"), "pointer drag selects text");
    free(r);
    /* Ctrl+C (keysym 'c' = 0x63 with WPE_MODIFIER_KEYBOARD_CONTROL = 1). */
    uint32_t c_down[5] = {ORB_WV_IN_KEY, 0x63, 1, ORB_WV_KEY_KEYSYM, 1};
    uint32_t c_up[5]   = {ORB_WV_IN_KEY, 0x63, 0, ORB_WV_KEY_KEYSYM, 1};
    lean_ui_wvh_send(h, ORB_WV_INPUT, c_down, sizeof c_down, NULL, 0);
    lean_ui_wvh_send(h, ORB_WV_INPUT, c_up, sizeof c_up, NULL, 0);
    for (double end = now_s() + 0.3; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    /* Clear #t, then paste via Ctrl+V and verify exact single paste ("hello"). */
    r = lean_ui_wvh_eval(h, "document.getElementById('t').value = ''; 'ok'", 5000, &ok, on_msg, NULL);
    free(r);
    input(h, ORB_WV_IN_MOVE, 200, 30, 0);
    input(h, ORB_WV_IN_BUTTON, 200, 30, 0x110 | 0x10000);
    input(h, ORB_WV_IN_BUTTON, 200, 30, 0x110);
    for (double end = now_s() + 0.2; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    uint32_t v_down[5] = {ORB_WV_IN_KEY, 0x76, 1, ORB_WV_KEY_KEYSYM, 1};
    uint32_t v_up[5]   = {ORB_WV_IN_KEY, 0x76, 0, ORB_WV_KEY_KEYSYM, 1};
    lean_ui_wvh_send(h, ORB_WV_INPUT, v_down, sizeof v_down, NULL, 0);
    lean_ui_wvh_send(h, ORB_WV_INPUT, v_up, sizeof v_up, NULL, 0);
    for (double end = now_s() + 0.3; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "document.getElementById('t').value", 5000, &ok, on_msg, NULL);
    printf("     input after Ctrl+C/Ctrl+V: '%s'\n", r ? r : "(none)");
    check(ok && r && !strcmp(r, "hello"), "Ctrl+C copies selection and Ctrl+V pastes it once");
    free(r);

    r = lean_ui_wvh_eval(h, "document.body.style.background = '#008000'; 'ok'", 10000, &ok, on_msg, NULL);
    free(r);
    uint32_t size[3] = {160, 100, 120};
    lean_ui_wvh_send(h, ORB_WV_RESIZE, size, sizeof size, NULL, 0);
    check(wait_frame(h, 160, 100, 150, 90, green, 10), "resize to 160x100 repaints, new background");

    uint32_t hidpi[3] = {320, 200, 240};
    lean_ui_wvh_send(h, ORB_WV_RESIZE, hidpi, sizeof hidpi, NULL, 0);
    check(wait_frame(h, 320, 200, 150, 150, blue, 10), "scale 2: 320x200 buffer, 100px box covers 200 px");

    r = lean_ui_wvh_eval(h, "document.body.style.height = '4000px'; window.scrollTo(0, 0); window.__wheels = 0;"
                            "addEventListener('wheel', () => window.__wheels++, {passive: true}); 'ok'", 5000, &ok, on_msg, NULL);
    free(r);
    input(h, ORB_WV_IN_MOVE, 80, 60, 0);
    for (int i = 0; i < 3; i++) input(h, ORB_WV_IN_SCROLL, 0, 120, 0);
    for (double end = now_s() + 1; now_s() < end;) lean_ui_wvh_pump(h, 50, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "scrollY + ',' + window.__wheels", 2000, &ok, on_msg, NULL);
    int sy = 0, wc = 0;
    check(r && sscanf(r, "%d,%d", &sy, &wc) == 2 && sy == 180 && wc >= 1,
          "wheel scrolls the page (exact coalesced distance) and fires wheel listeners");
    free(r);

    /* HiDPI (scale 2: 320x200 buffer -> 160x100 logical): verify pointer coordinates land at the
     * exact logical pixel (not scaled twice!) and left-button drag selects text. */
    r = lean_ui_wvh_eval(h,
        "window.scrollTo(0, 0); document.body.innerHTML = '<div id=\"t\" style=\"position:fixed;left:10px;top:40px;font:16px monospace;user-select:text\">HELLO_SELECTION</div>';"
        "window.__md = ''; addEventListener('mousedown', e => window.__md = Math.round(e.clientX)+','+Math.round(e.clientY), {once:true}); 'ok'",
        5000, &ok, on_msg, NULL);
    free(r);
    for (double end = now_s() + 0.15; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    /* Device (24, 96) at scale 2 -> logical (12, 48), inside #t (left=10, top=40, height~18). */
    input(h, ORB_WV_IN_MOVE, 24, 96, 0);
    input(h, ORB_WV_IN_BUTTON, 24, 96, 0x110 | 0x10000);
    input(h, ORB_WV_IN_MOVE, 180, 96, 0);
    input(h, ORB_WV_IN_BUTTON, 180, 96, 0x110);
    for (double end = now_s() + 0.25; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "window.__md + '|' + window.getSelection().toString()", 2000, &ok, on_msg, NULL);
    printf("     hidpi click+select: %s\n", r ? r : "(null)");
    check(r && strstr(r, "12,48|") != NULL && strstr(r, "HELLO") != NULL,
          "scale 2 pointer coordinates match logical px and drag selects text");
    free(r);

    /* Fractional scale 1.6 (scale120 = 192, e.g. MacBook Air 2560x1664 @ 1.6x): check buffer size,
     * devicePixelRatio, and click+drag hit coordinates. */
    uint32_t frac[3] = {320, 200, 192};
    lean_ui_wvh_send(h, ORB_WV_RESIZE, frac, sizeof frac, NULL, 0);
    for (double end = now_s() + 0.3; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h,
        "window.__md2=''; addEventListener('mousedown', e => window.__md2 = Math.round(e.clientX)+','+Math.round(e.clientY), {once:true});"
        "window.devicePixelRatio + ',' + window.innerWidth + 'x' + window.innerHeight", 5000, &ok, on_msg, NULL);
    printf("     scale 1.6 metrics: buf=%ux%u dpr/inner=%s\n", fw, fh, r ? r : "(null)");
    free(r);
    /* Device (20, 77) at scale 1.6 -> logical (12.5, 48.1), inside #t (left=10, top=40). */
    input(h, ORB_WV_IN_MOVE, 20, 77, 0);
    input(h, ORB_WV_IN_BUTTON, 20, 77, 0x110 | 0x10000);
    input(h, ORB_WV_IN_MOVE, 160, 77, 0);
    input(h, ORB_WV_IN_BUTTON, 160, 77, 0x110);
    for (double end = now_s() + 0.25; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "window.__md2 + '|' + window.getSelection().toString()", 2000, &ok, on_msg, NULL);
    printf("     scale 1.6 click+select: %s\n", r ? r : "(null)");
    check(r && strstr(r, "12,48|") != NULL && strstr(r, "HELLO") != NULL,
          "scale 1.6 pointer coordinates match logical px and drag selects text");
    free(r);

    /* Desktop hover capability (`@media (hover: hover)`) and right-click WebView context menu. */
    r = lean_ui_wvh_eval(h, "String(window.matchMedia('(hover: hover)').matches)", 2000, &ok, on_msg, NULL);
    check(r && !strcmp(r, "true"), "WPE headless display advertises mouse hover (@media (hover: hover))");
    free(r);
    inbox[0] = '\0';
    input(h, ORB_WV_IN_BUTTON, 40, 77, 0x111 | 0x10000);
    input(h, ORB_WV_IN_BUTTON, 40, 77, 0x111);
    check(wait_msg(h, "\"__leanui_web_menu\"", 5) && strstr(inbox, "\"copy\":true") != NULL,
          "right-click on selected text emits __leanui_web_menu with copy enabled");

    /* Fractional scale 1.6 non-multiple-of-8 size (322x380) + subpixel 1px CSS borders:
     * buffer matches 322x380 1:1 (no 321x379 truncation) and all 7 subpixel chips keep both
     * top and bottom 1px borders without WebKit fractional deviceScaleFactor dropouts. */
    uint32_t frac_odd[3] = {322, 380, 192};
    lean_ui_wvh_send(h, ORB_WV_RESIZE, frac_odd, sizeof frac_odd, NULL, 0);
    r = lean_ui_wvh_eval(h,
        "document.body.style.cssText = 'margin:0;background:#212121;padding:8px 11px;font:13px sans-serif';"
        "document.body.innerHTML = [3.0,3.2,3.3,3.5,3.7,3.9,4.1].map(d => "
        "'<div style=\"margin-top:'+d+'px\"><span style=\"box-sizing:border-box;height:24px;padding:0 8px;"
        "border-radius:999px;background:rgba(134,174,228,0.14);border:1px solid rgba(134,174,228,0.38);"
        "display:inline-flex;align-items:center;color:#86aee4\">Goal</span></div>').join(''); 'ok'",
        5000, &ok, on_msg, NULL);
    free(r);
    for (double end = now_s() + 0.35; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    check(fw == 322 && fh == 380, "scale 1.6 odd buffer size 322x380 matches 1:1 without truncation");
    if (rgba && !opaque_frames && fw == 322 && fh == 380) {
        int chips = 0, border_ok = 0, in_seg = 0, top_b = 0, prev_b = 0, prev2_b = 0;
        for (uint32_t y = 0; y < fh; y++) {
            uint8_t blue = rgba[((size_t)y * fw + 45) * 4 + 2];
            if (blue > 35) {
                if (!in_seg) { in_seg = 1; top_b = blue; prev_b = blue; prev2_b = blue; }
                else { prev2_b = prev_b; prev_b = blue; }
            } else if (in_seg) {
                chips++;
                if (top_b > 75 && (prev_b > 75 || prev2_b > 75)) border_ok++;
                in_seg = 0;
            }
        }
        check(chips == 7 && border_ok == 7, "scale 1.6 preserves top and bottom 1px CSS borders across all 7 subpixel offsets");
    }

    /* Multi-frame touchpad gesture (3 ticks spaced 12 ms apart) engages kinetic coasting. */
    r = lean_ui_wvh_eval(h, "document.body.style.height = '12000px'; window.scrollTo(0, 0); 'ok'", 5000, &ok, on_msg, NULL);
    free(r);
    input(h, ORB_WV_IN_MOVE, 80, 60, 0);
    for (int i = 0; i < 3; i++) {
        input(h, ORB_WV_IN_SCROLL, 0, 48, 0); /* 30 logical px at scale 1.6 -> raw sum = 90 px */
        for (double end = now_s() + 0.014; now_s() < end;) lean_ui_wvh_pump(h, 5, on_msg, NULL), take_any(h);
    }
    for (double end = now_s() + 0.45; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(scrollY))", 2000, &ok, on_msg, NULL);
    int ksy = r ? atoi(r) : 0;
    printf("     kinetic scrollY after 90px gesture: %d\n", ksy);
    check(ksy > 110, "multi-frame touchpad scroll coasts smoothly with kinetic momentum");
    free(r);

    /* Subpx fallback timer (no axis_stop) + supra-linear flick acceleration + chained-flick momentum stacking. */
    const uint32_t subpx_finger = 1u | 2u;       /* ORB_WV_SCROLL_SUBPX | ORB_WV_SCROLL_FINGER */
    const uint32_t subpx_stop   = 1u | 2u | 4u;  /* + ORB_WV_SCROLL_STOP */
    const uint32_t wheel_stop   = 1u | 4u;       /* non-finger stop: resets any active kinetic coast */
    input(h, ORB_WV_IN_SCROLL, 0, 0, wheel_stop);
    r = lean_ui_wvh_eval(h, "document.body.style.height = '20000px'; window.scrollTo(0, 0); 'ok'", 2000, &ok, on_msg, NULL);
    free(r);
    for (int i = 0; i < 4; i++) {
        input(h, ORB_WV_IN_SCROLL, 0, 14 * 64, subpx_finger); /* 14 logical px per tick (raw sum = 56 px) */
        for (double end = now_s() + 0.018; now_s() < end;) lean_ui_wvh_pump(h, 4, on_msg, NULL), take_any(h);
    }
    /* Deliberately omit ORB_WV_SCROLL_STOP first: 32 ms fallback timer must still engage coasting for is_subpx! */
    for (double end = now_s() + 0.85; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(scrollY))", 2000, &ok, on_msg, NULL);
    int single_flick = r ? atoi(r) : 0;
    printf("     subpx fallback single-flick scrollY (raw 56px): %d\n", single_flick);
    check(single_flick > 220, "is_subpx fallback timer engages supra-linear accelerated coasting");
    free(r);

    /* Chained-flick momentum stacking: two rapid same-direction flicks stack 0.75x coast velocity
     * (unstacked touch-down at 45 ms would cancel ~90% of flick 0's coast -> ~1.10x single_flick;
     * stacked reaches ~1.75x single_flick). */
    input(h, ORB_WV_IN_SCROLL, 0, 0, wheel_stop);
    r = lean_ui_wvh_eval(h, "window.scrollTo(0, 0); 'ok'", 2000, &ok, on_msg, NULL);
    free(r);
    for (int flick = 0; flick < 2; flick++) {
        for (int i = 0; i < 4; i++) {
            input(h, ORB_WV_IN_SCROLL, 0, 14 * 64, subpx_finger);
            for (double end = now_s() + 0.018; now_s() < end;) lean_ui_wvh_pump(h, 4, on_msg, NULL), take_any(h);
        }
        input(h, ORB_WV_IN_SCROLL, 0, 0, subpx_stop);
        if (flick == 0) {
            /* Brief 45 ms coast before chaining the second flick (< 220 ms window). */
            for (double end = now_s() + 0.045; now_s() < end;) lean_ui_wvh_pump(h, 10, on_msg, NULL), take_any(h);
        }
    }
    for (double end = now_s() + 0.90; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(scrollY))", 2000, &ok, on_msg, NULL);
    int chained_flick = r ? atoi(r) : 0;
    printf("     chained two-flick scrollY: %d vs single %d\n", chained_flick, single_flick);
    check(chained_flick > single_flick * 7 / 5, "chained same-direction flicks stack kinetic momentum");
    free(r);

    /* Opposite-direction scroll while coasting brakes momentum immediately (never stacks forward). */
    input(h, ORB_WV_IN_SCROLL, 0, 0, wheel_stop);
    r = lean_ui_wvh_eval(h, "window.scrollTo(0, 1000); 'ok'", 2000, &ok, on_msg, NULL);
    free(r);
    for (int i = 0; i < 4; i++) {
        input(h, ORB_WV_IN_SCROLL, 0, 20 * 64, subpx_finger);
        for (double end = now_s() + 0.016; now_s() < end;) lean_ui_wvh_pump(h, 4, on_msg, NULL), take_any(h);
    }
    input(h, ORB_WV_IN_SCROLL, 0, 0, subpx_stop);
    for (double end = now_s() + 0.040; now_s() < end;) lean_ui_wvh_pump(h, 10, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_SCROLL, 0, -10 * 64, subpx_finger);
    input(h, ORB_WV_IN_SCROLL, 0, 0, subpx_stop);
    r = lean_ui_wvh_eval(h, "String(Math.round(scrollY))", 2000, &ok, on_msg, NULL);
    int brake_y0 = r ? atoi(r) : 0;
    free(r);
    for (double end = now_s() + 0.30; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(scrollY))", 2000, &ok, on_msg, NULL);
    int brake_y1 = r ? atoi(r) : 0;
    free(r);
    check(brake_y1 <= brake_y0, "opposite-direction finger scroll brakes forward coast immediately");

    /* Moving fingers back onto the touchpad (ORB_WV_IN_MOVE) while coasting brakes inertia immediately. */
    input(h, ORB_WV_IN_SCROLL, 0, 0, wheel_stop);
    r = lean_ui_wvh_eval(h, "window.scrollTo(0, 1000); 'ok'", 2000, &ok, on_msg, NULL);
    free(r);
    input(h, ORB_WV_IN_MOVE, 80, 60, 0);
    for (int i = 0; i < 4; i++) {
        input(h, ORB_WV_IN_SCROLL, 0, 20 * 64, subpx_finger);
        for (double end = now_s() + 0.016; now_s() < end;) lean_ui_wvh_pump(h, 4, on_msg, NULL), take_any(h);
    }
    input(h, ORB_WV_IN_SCROLL, 0, 0, subpx_stop);
    for (double end = now_s() + 0.040; now_s() < end;) lean_ui_wvh_pump(h, 10, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_MOVE, 88, 66, 0);
    r = lean_ui_wvh_eval(h, "String(Math.round(scrollY))", 2000, &ok, on_msg, NULL);
    int move_brake_y0 = r ? atoi(r) : 0;
    free(r);
    for (double end = now_s() + 0.30; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(scrollY))", 2000, &ok, on_msg, NULL);
    int move_brake_y1 = r ? atoi(r) : 0;
    free(r);
    check(move_brake_y1 <= move_brake_y0, "moving fingers on touchpad during coast brakes inertia immediately");

    /* Horizontal kinetic coasting on a nested horizontal scroller survives a duplicate multi-axis axis_stop. */
    r = lean_ui_wvh_eval(h,
        "(() => { const d = document.createElement('div'); d.id='hscroll';"
        "d.style.cssText='position:fixed;left:0;top:0;width:200px;height:120px;overflow-x:auto;overflow-y:hidden';"
        "d.innerHTML='<div style=\"width:4000px;height:100px\"></div>'; document.body.appendChild(d); return 'ok'; })()",
        2000, &ok, on_msg, NULL);
    free(r);
    input(h, ORB_WV_IN_MOVE, 60, 60, 0);
    for (int i = 0; i < 4; i++) {
        input(h, ORB_WV_IN_SCROLL, 24 * 64, 0, subpx_finger);
        for (double end = now_s() + 0.016; now_s() < end;) lean_ui_wvh_pump(h, 4, on_msg, NULL), take_any(h);
    }
    r = lean_ui_wvh_eval(h, "String(Math.round(document.getElementById('hscroll').scrollLeft))", 2000, &ok, on_msg, NULL);
    int hx0 = r ? atoi(r) : 0;
    free(r);
    input(h, ORB_WV_IN_SCROLL, 0, 0, subpx_stop);
    for (double end = now_s() + 0.012; now_s() < end;) lean_ui_wvh_pump(h, 4, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_SCROLL, 0, 0, subpx_stop); /* duplicate second-axis stop must not cancel coast */
    for (double end = now_s() + 0.35; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(document.getElementById('hscroll').scrollLeft))", 2000, &ok, on_msg, NULL);
    int hx1 = r ? atoi(r) : 0;
    free(r);
    check(hx1 > hx0 + 40, "horizontal kinetic inertia coasts smoothly and ignores duplicate multi-axis axis_stop");

    /* Held BackSpace (0xff08) and Delete (0xffff) key-repeat deletes multiple characters continuously. */
    r = lean_ui_wvh_eval(h,
        "(() => { document.body.innerHTML = '<input id=\"rep\" value=\"abcdef\" style=\"position:fixed;left:10px;top:10px\">';"
        "const rEl = document.getElementById('rep'); rEl.focus(); rEl.setSelectionRange(3, 3); return 'ok'; })()",
        2000, &ok, on_msg, NULL);
    free(r);
    for (int i = 0; i < 2; i++) input(h, ORB_WV_IN_KEY, 0xff08, 1, ORB_WV_KEY_KEYSYM);
    input(h, ORB_WV_IN_KEY, 0xff08, 0, ORB_WV_KEY_KEYSYM);
    for (int i = 0; i < 2; i++) input(h, ORB_WV_IN_KEY, 0xffff, 1, ORB_WV_KEY_KEYSYM);
    input(h, ORB_WV_IN_KEY, 0xffff, 0, ORB_WV_KEY_KEYSYM);
    for (double end = now_s() + 0.20; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "document.getElementById('rep').value", 2000, &ok, on_msg, NULL);
    check(r && !strcmp(r, "af"), "repeated BackSpace and Delete KEY_DOWN events delete continuously");
    free(r);

    /* Page zoom: Ctrl+= (+0.1 twice -> 1.2x), Ctrl+- (-0.1 -> 1.1x), Ctrl+0 (reset -> 1.0x). */
    r = lean_ui_wvh_eval(h, "String(Math.round(window.innerWidth))", 2000, &ok, on_msg, NULL);
    int iw0 = r ? atoi(r) : 0;
    free(r);
    uint32_t zi_down[5] = {ORB_WV_IN_KEY, '=', 1, ORB_WV_KEY_KEYSYM, ORB_WV_MOD_CTRL};
    uint32_t zi_up[5]   = {ORB_WV_IN_KEY, '=', 0, ORB_WV_KEY_KEYSYM, ORB_WV_MOD_CTRL};
    for (int i = 0; i < 2; i++) {
        lean_ui_wvh_send(h, ORB_WV_INPUT, zi_down, sizeof zi_down, NULL, 0);
        lean_ui_wvh_send(h, ORB_WV_INPUT, zi_up, sizeof zi_up, NULL, 0);
    }
    for (double end = now_s() + 0.2; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(window.innerWidth))", 2000, &ok, on_msg, NULL);
    int iw_zoomed = r ? atoi(r) : 0;
    free(r);
    uint32_t zo_down[5] = {ORB_WV_IN_KEY, '-', 1, ORB_WV_KEY_KEYSYM, ORB_WV_MOD_CTRL};
    uint32_t zo_up[5]   = {ORB_WV_IN_KEY, '-', 0, ORB_WV_KEY_KEYSYM, ORB_WV_MOD_CTRL};
    lean_ui_wvh_send(h, ORB_WV_INPUT, zo_down, sizeof zo_down, NULL, 0);
    lean_ui_wvh_send(h, ORB_WV_INPUT, zo_up, sizeof zo_up, NULL, 0);
    for (double end = now_s() + 0.15; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(window.innerWidth))", 2000, &ok, on_msg, NULL);
    int iw_step_back = r ? atoi(r) : 0;
    free(r);
    uint32_t zr_down[5] = {ORB_WV_IN_KEY, '0', 1, ORB_WV_KEY_KEYSYM, ORB_WV_MOD_CTRL};
    uint32_t zr_up[5]   = {ORB_WV_IN_KEY, '0', 0, ORB_WV_KEY_KEYSYM, ORB_WV_MOD_CTRL};
    lean_ui_wvh_send(h, ORB_WV_INPUT, zr_down, sizeof zr_down, NULL, 0);
    lean_ui_wvh_send(h, ORB_WV_INPUT, zr_up, sizeof zr_up, NULL, 0);
    for (double end = now_s() + 0.2; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "String(Math.round(window.innerWidth))", 2000, &ok, on_msg, NULL);
    int iw_reset = r ? atoi(r) : 0;
    printf("     zoom innerWidth: base=%d zoomed=%d step_back=%d reset=%d\n", iw0, iw_zoomed, iw_step_back, iw_reset);
    check(iw0 > 0 && iw_zoomed < iw0 && iw_step_back > iw_zoomed && iw_reset == iw0,
          "Ctrl+=/Ctrl+-/Ctrl+0 zoom in, zoom out, and reset page zoom level");
    free(r);

    /* Non-US layout keysym (French 'é' = 0x00e9) + reload __leanui_loaded recovery. */
    r = lean_ui_wvh_eval(h, "document.body.innerHTML = '<input id=\"fr\">'; const el = document.getElementById('fr'); el.focus();"
                            "window.__frkd = ''; addEventListener('keydown', e => window.__frkd += e.key); 'ok'", 2000, &ok, on_msg, NULL);
    free(r);
    uint32_t fr_down[5] = {ORB_WV_IN_KEY, 0x00e9, 1, ORB_WV_KEY_KEYSYM, 0};
    uint32_t fr_up[5]   = {ORB_WV_IN_KEY, 0x00e9, 0, ORB_WV_KEY_KEYSYM, 0};
    lean_ui_wvh_send(h, ORB_WV_INPUT, fr_down, sizeof fr_down, NULL, 0);
    lean_ui_wvh_send(h, ORB_WV_INPUT, fr_up, sizeof fr_up, NULL, 0);
    for (double end = now_s() + 0.2; now_s() < end;) lean_ui_wvh_pump(h, 20, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "window.__frkd + '|' + document.getElementById('fr').value", 2000, &ok, on_msg, NULL);
    printf("     non-US keysym 0x00e9 kd|val: %s\n", r ? r : "(null)");
    check(r && strstr(r, "\xc3\xa9") != NULL, "non-US keysym absent from US keymap dispatches with fallback keycode");
    free(r);

    /* QWERTY International dead-key preedit + composed accents on <textarea> (OrbIme). */
    r = lean_ui_wvh_eval(h, "document.body.innerHTML = '<textarea id=\"ta\"></textarea>';"
                            "const ta = document.getElementById('ta'); ta.focus();"
                            "window.__comp = []; ta.addEventListener('compositionupdate', e => window.__comp.push(e.data)); 'ok'",
                            2000, &ok, on_msg, NULL);
    free(r);
    for (double end = now_s() + 0.1; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_KEY, 'c', 1, ORB_WV_KEY_KEYSYM);
    input(h, ORB_WV_IN_KEY, 'c', 0, 0);
    input_text(h, ORB_WV_IN_IME_PREEDIT, 1, 1, 0, "'");
    for (double end = now_s() + 0.1; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "document.getElementById('ta').value + '|' + window.__comp.join(',')", 2000, &ok, on_msg, NULL);
    check(r && strcmp(r, "c'|'") == 0, "dead-acute preedit displays underlined apostrophe inside <textarea>");
    free(r);
    input_text(h, ORB_WV_IN_IME_COMMIT, 0, 0, 0, "\xc3\xa9");
    input_text(h, ORB_WV_IN_IME_PREEDIT, 0, 0, 0, "");
    input_text(h, ORB_WV_IN_IME_PREEDIT, 1, 1, 0, "`");
    input_text(h, ORB_WV_IN_IME_PREEDIT, 0, 0, 0, ""); /* cancelled dead-grave */
    input_text(h, ORB_WV_IN_IME_PREEDIT, 1, 1, 0, "'");
    input_text(h, ORB_WV_IN_IME_COMMIT, 0, 0, 0, "'");  /* dead-acute + Space -> literal "'" */
    input_text(h, ORB_WV_IN_IME_PREEDIT, 0, 0, 0, "");
    input_text(h, ORB_WV_IN_IME_PREEDIT, 1, 1, 0, "'");
    input_text(h, ORB_WV_IN_IME_COMMIT, 0, 0, 0, "'s"); /* macOS us(intl) .XCompose: dead-acute + s -> "'s" */
    input_text(h, ORB_WV_IN_IME_PREEDIT, 0, 0, 0, "");
    for (double end = now_s() + 0.15; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "document.getElementById('ta').value", 2000, &ok, on_msg, NULL);
    printf("     textarea dead-key sequence result: %s\n", r ? r : "(null)");
    check(r && strcmp(r, "c\xc3\xa9''s") == 0, "dead-key composition commits é, cancels grave, and commits 1-byte and 2-byte us(intl) sequences");
    free(r);

    /* Touchpad/wheel scroll while pointer rests over floating .dock sibling reaches true bottom of .scroll. */
    r = lean_ui_wvh_eval(h,
        "document.body.style.cssText = 'margin:0;overflow:hidden';"
        "document.body.innerHTML = '<div style=\"height:200px;display:flex;flex-direction:column\">"
        "<div id=\"sc\" class=\"scroll\" style=\"flex:1;overflow-y:auto\"><div style=\"height:900px\"></div></div>"
        "<div class=\"dock\" style=\"height:60px;margin-top:-60px;position:relative;z-index:2\">"
        "<div class=\"col\" style=\"height:60px\"></div></div></div>';"
        "window.__scWheels = 0; document.getElementById('sc').addEventListener('wheel', () => window.__scWheels++); 'ok'",
        2000, &ok, on_msg, NULL);
    free(r);
    for (double end = now_s() + 0.1; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_MOVE, 160, 175, 0); /* inside .dock > .col at bottom of 320x200 view */
    for (int i = 0; i < 6; i++) {
        input(h, ORB_WV_IN_SCROLL, 0, 200 * 120, 1);
        for (double end = now_s() + 0.04; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    }
    r = lean_ui_wvh_eval(h, "(() => { const s = document.getElementById('sc'); return (s.scrollHeight - s.clientHeight - s.scrollTop) + '|' + window.__scWheels; })()",
                         2000, &ok, on_msg, NULL);
    printf("     dock scroll gap|wheels: %s\n", r ? r : "(null)");
    double dock_gap = 999; int sc_wheels = 0;
    check(r && sscanf(r, "%lf|%d", &dock_gap, &sc_wheels) == 2 && dock_gap < 0.5 && sc_wheels > 0,
          "scrolling over floating .dock routes wheel + scrollTop to sibling .scroll all the way to bottom");
    free(r);

    /* Text selection regressions at fractional 1.6x scale (scale120 = 192):
     * 1) Starting on or dragging across inline .file-reference spans selects the exact text.
     * 2) Clicking Line 1 and immediately dragging 10 CSS px below on Line 2 never snaps onto Line 1.
     * 3) Right-click context-menu interception (0x111 down without 0x111 up) clears BUTTON3 so the next drag works. */
    uint32_t frac_sel[3] = {640, 320, 192};
    lean_ui_wvh_send(h, ORB_WV_RESIZE, frac_sel, sizeof frac_sel, NULL, 0);
    for (double end = now_s() + 0.15; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h,
        "document.body.style.cssText = 'margin:0;font:13px/20px sans-serif;user-select:text;-webkit-user-select:text';"
        "document.body.innerHTML = '<div style=\"padding:10px 20px\">"
        "<div id=\"l1\">UPPER_LINE_ALPHA_BETA</div>"
        "<div id=\"l2\"><span role=\"button\" tabindex=\"0\" class=\"file-reference\" style=\"display:inline;user-select:text;-webkit-user-select:text\"><code>orb/src/App.tsx</code></span> tail words</div>"
        "</div>';"
        "(() => { const a = document.getElementById('l1').getBoundingClientRect();"
        "const b = document.getElementById('l2').getBoundingClientRect();"
        "return Math.round(a.left + 6) + ',' + Math.round(a.bottom - 3) + ',' + Math.round(b.top + 7) + ',' + Math.round(b.left + 4) + ',' + Math.round(b.right - 4); })()",
        2000, &ok, on_msg, NULL);
    int sx0 = 0, sy1 = 0, sy2 = 0, sbx0 = 0, sbx1 = 0;
    if (r) sscanf(r, "%d,%d,%d,%d,%d", &sx0, &sy1, &sy2, &sbx0, &sbx1);
    free(r);
    /* Right-click down without matching up (LeanUI GPU context menu consumes the release). */
    input(h, ORB_WV_IN_MOVE, (int)(sx0 * 1.6), (int)(sy1 * 1.6), 0);
    input(h, ORB_WV_IN_BUTTON, (int)(sx0 * 1.6), (int)(sy1 * 1.6), 0x111 | 0x10000);
    for (double end = now_s() + 0.12; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    /* Left-click at bottom of Line 1 (sy1), then within 80 ms drag 10 CSS px below on Line 2 (sy2) starting inside .file-reference! */
    input(h, ORB_WV_IN_MOVE, (int)(sx0 * 1.6), (int)(sy1 * 1.6), 0);
    input(h, ORB_WV_IN_BUTTON, (int)(sx0 * 1.6), (int)(sy1 * 1.6), 0x110 | 0x10000);
    input(h, ORB_WV_IN_BUTTON, (int)(sx0 * 1.6), (int)(sy1 * 1.6), 0x110);
    for (double end = now_s() + 0.06; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_MOVE, (int)(sbx0 * 1.6), (int)(sy2 * 1.6), 0);
    input(h, ORB_WV_IN_BUTTON, (int)(sbx0 * 1.6), (int)(sy2 * 1.6), 0x110 | 0x10000);
    for (double end = now_s() + 0.03; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_MOVE, (int)((sbx0 + 80) * 1.6), (int)(sy2 * 1.6), 0);
    for (double end = now_s() + 0.03; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_MOVE, (int)(sbx1 * 1.6), (int)(sy2 * 1.6), 0);
    for (double end = now_s() + 0.03; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    input(h, ORB_WV_IN_BUTTON, (int)(sbx1 * 1.6), (int)(sy2 * 1.6), 0x110);
    for (double end = now_s() + 0.08; now_s() < end;) lean_ui_wvh_pump(h, 15, on_msg, NULL), take_any(h);
    r = lean_ui_wvh_eval(h, "window.getSelection().toString()", 2000, &ok, on_msg, NULL);
    printf("     1.6x adjacent-line + file-reference selection after right-click: '%s'\n", r ? r : "(null)");
    check(r && strstr(r, "src/App.tsx") != NULL && strstr(r, "tail") != NULL && strstr(r, "UPPER_LINE") == NULL,
          "click-then-drag 10px below at 1.6x after right-click selects inline .file-reference on Line 2 without snapping to Line 1");
    free(r);

    inbox[0] = '\0';
    lean_ui_wvh_send(h, ORB_WV_LOAD_HTML, page, strlen(page), NULL, 0);
    check(wait_msg(h, "{\"command\":\"__leanui_loaded\"}", 10), "reloading the page emits __leanui_loaded again");

    if (argc > 1 && rgba) {
        FILE *f = fopen(argv[1], "wb");
        if (f) {
            fprintf(f, "P6\n%u %u\n255\n", fw, fh);
            for (size_t i = 0; i < (size_t)fw * fh; i++) fwrite(rgba + i * 4, 1, 3, f);
            fclose(f);
        }
    }
    lean_ui_wvh_close(h);
    printf("     frames %u (DMA-BUF %u, of which %u tiled)\n", frames, dmabuf_frames, opaque_frames);
    printf("%s (%d failures)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}
