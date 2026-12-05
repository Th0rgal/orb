/* Input from LeanUI (ORB_WV_INPUT) turned into WPEPlatform events on the view. */
#include "host.h"

static guint wpe_button(uint32_t b) {
    switch (b) {
    case 0x110: return WPE_BUTTON_PRIMARY; /* evdev BTN_LEFT */
    case 0x111: return WPE_BUTTON_SECONDARY;
    case 0x112: return WPE_BUTTON_MIDDLE;
    default: return b ? b : WPE_BUTTON_PRIMARY;
    }
}

/* Last pointer position (logical px): wheel events are hit-tested there, as WPEWaylandSeat does. */
static double pointer_x, pointer_y;

/* Coalesce high-frequency touchpad scroll events so at most one JS scroll dispatch is in flight
 * at a time; queued deltas accumulate without loss and flush immediately on completion. */
static int scroll_inflight;
static double scroll_dx, scroll_dy;
static guint32 scroll_mods;

static void flush_scroll(void);

static void on_scroll_done(GObject *src, GAsyncResult *res, gpointer data) {
    (void)data;
    JSCValue *v = webkit_web_view_call_async_javascript_function_finish(WEBKIT_WEB_VIEW(src), res, NULL);
    g_clear_object(&v);
    scroll_inflight = 0;
    if (scroll_dx != 0.0 || scroll_dy != 0.0) flush_scroll();
}

static void flush_scroll(void) {
    if (scroll_inflight || !orb_host.web || (scroll_dx == 0.0 && scroll_dy == 0.0)) return;
    double dx = scroll_dx, dy = scroll_dy;
    guint32 m = scroll_mods;
    scroll_dx = scroll_dy = 0.0;
    scroll_inflight = 1;
    GVariantDict args;
    g_variant_dict_init(&args, NULL);
    g_variant_dict_insert(&args, "x", "d", pointer_x);
    g_variant_dict_insert(&args, "y", "d", pointer_y);
    g_variant_dict_insert(&args, "dx", "d", dx);
    g_variant_dict_insert(&args, "dy", "d", dy);
    g_variant_dict_insert(&args, "m", "u", m);
    static const char js[] =
        "const fn=window.__orbWpeScroll||(window.__orbWpeScroll=(x,y,dx,dy,m)=>{"
        "const el=document.elementFromPoint(x,y)||document.documentElement;"
        "const ev=new WheelEvent('wheel',{bubbles:true,cancelable:true,clientX:x,clientY:y,deltaX:dx,deltaY:dy,"
        "deltaMode:0,ctrlKey:!!(m&1),shiftKey:!!(m&2),altKey:!!(m&4),metaKey:!!(m&8)});"
        "if(!el.dispatchEvent(ev))return;"
        "let cur=el;"
        "while(cur&&cur!==document.documentElement&&cur!==document.body){"
        "const cs=getComputedStyle(cur);"
        "const oy=cs.overflowY,ox=cs.overflowX;"
        "const sy=(oy==='auto'||oy==='scroll'||oy==='overlay')&&cur.scrollHeight>cur.clientHeight+1;"
        "const sx=(ox==='auto'||ox==='scroll'||ox==='overlay')&&cur.scrollWidth>cur.clientWidth+1;"
        "const canY=sy&&(dy<0?cur.scrollTop>0:dy>0&&cur.scrollTop+cur.clientHeight<cur.scrollHeight-1);"
        "const canX=sx&&(dx<0?cur.scrollLeft>0:dx>0&&cur.scrollLeft+cur.clientWidth<cur.scrollWidth-1);"
        "if(canY||canX){cur.scrollBy({left:sx?dx:0,top:sy?dy:0,behavior:'instant'});return;}"
        "if((sy&&dy&&(cs.overscrollBehaviorY==='contain'||cs.overscrollBehaviorY==='none'))||"
        "(sx&&dx&&(cs.overscrollBehaviorX==='contain'||cs.overscrollBehaviorX==='none')))return;"
        "cur=cur.parentElement;}"
        "(document.scrollingElement||document.documentElement).scrollBy({left:dx,top:dy,behavior:'instant'});});"
        "fn(x,y,dx,dy,m);";
    webkit_web_view_call_async_javascript_function(orb_host.web, js, -1, g_variant_dict_end(&args),
                                                   NULL, NULL, NULL, on_scroll_done, NULL);
}

void orb_view_input(uint32_t kind, int32_t a, int32_t b, uint32_t c, uint32_t mods, const char *text, size_t len) {
    WPEView *v = orb_host.view;
    guint32 t = (guint32)(g_get_monotonic_time() / 1000);
    WPEModifiers m = (WPEModifiers)(mods & 0x1f);
    double x = a / orb_host.scale, y = b / orb_host.scale;
    WPEEvent *e = NULL;
    switch (kind) {
    case ORB_WV_IN_MOVE:
        pointer_x = x, pointer_y = y;
        e = wpe_event_pointer_move_new(WPE_EVENT_POINTER_MOVE, v, WPE_INPUT_SOURCE_MOUSE, t, m, x, y, 0, 0);
        break;
    case ORB_WV_IN_BUTTON: {
        guint btn = wpe_button(c & 0xffff), count = 0; /* WPE wants 0 on release */
        gboolean down = (c & 0x10000) != 0;
        pointer_x = x, pointer_y = y;
        if (down) count = wpe_view_compute_press_count(v, x, y, btn, t);
        e = wpe_event_pointer_button_new(down ? WPE_EVENT_POINTER_DOWN : WPE_EVENT_POINTER_UP, v,
                                         WPE_INPUT_SOURCE_MOUSE, t, m, btn, x, y, count);
        break;
    }
    case ORB_WV_IN_SCROLL:
        scroll_dx += a / orb_host.scale;
        scroll_dy += b / orb_host.scale;
        scroll_mods = (guint32)m;
        flush_scroll();
        return;
    case ORB_WV_IN_KEY: {
        guint keycode = (guint)a + 8, keyval = 0; /* evdev -> xkb keycode */
        WPEKeymap *km = wpe_display_get_keymap(wpe_view_get_display(v));
        if (c & ORB_WV_KEY_KEYSYM) {
            /* A keysym: its first physical key gives the keycode (KeyboardEvent.code). */
            WPEKeymapEntry *entries = NULL;
            guint n = 0;
            keyval = (guint)a, keycode = 0;
            if (wpe_keymap_get_entries_for_keyval(km, keyval, &entries, &n) && n > 0) keycode = entries[0].keycode;
            g_free(entries);
        } else wpe_keymap_translate_keyboard_state(km, keycode, m, 0, &keyval, NULL, NULL, NULL);
        e = wpe_event_keyboard_new(b ? WPE_EVENT_KEYBOARD_KEY_DOWN : WPE_EVENT_KEYBOARD_KEY_UP, v,
                                   WPE_INPUT_SOURCE_KEYBOARD, t, m, keycode, keyval);
        break;
    }
    case ORB_WV_IN_IME_COMMIT:
    case ORB_WV_IN_IME_PREEDIT:
        orb_ime_input(kind, (uint32_t)a, (uint32_t)b, text, len);
        return;
    case ORB_WV_IN_FOCUS:
        if (a) { orb_clipboard_sync(); wpe_view_focus_in(v); }
        else wpe_view_focus_out(v);
        return;
    default:
        return;
    }
    wpe_view_event(v, e);
    wpe_event_unref(e);
}
