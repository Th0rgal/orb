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
    case ORB_WV_IN_SCROLL: {
        double dx = a / orb_host.scale, dy = b / orb_host.scale;
        GVariantDict args;
        g_variant_dict_init(&args, NULL);
        g_variant_dict_insert(&args, "x", "d", pointer_x);
        g_variant_dict_insert(&args, "y", "d", pointer_y);
        g_variant_dict_insert(&args, "dx", "d", dx);
        g_variant_dict_insert(&args, "dy", "d", dy);
        g_variant_dict_insert(&args, "m", "u", (guint32)m);
        static const char js[] =
            "const el=document.elementFromPoint(x,y)||document.documentElement;"
            "const ev=new WheelEvent('wheel',{bubbles:true,cancelable:true,clientX:x,clientY:y,deltaX:dx,deltaY:dy,"
            "ctrlKey:!!(m&1),shiftKey:!!(m&2),altKey:!!(m&4),metaKey:!!(m&8)});"
            "if(el.dispatchEvent(ev)){"
            "let cur=el,done=false;"
            "while(cur&&cur!==document.documentElement&&cur!==document.body){"
            "const cs=getComputedStyle(cur);"
            "const sy=dy&&(cs.overflowY==='auto'||cs.overflowY==='scroll')&&cur.scrollHeight>cur.clientHeight;"
            "const sx=dx&&(cs.overflowX==='auto'||cs.overflowX==='scroll')&&cur.scrollWidth>cur.clientWidth;"
            "if(sy||sx){const oy=cur.scrollTop,ox=cur.scrollLeft;cur.scrollBy(dx,dy);"
            "if(cur.scrollTop!==oy||cur.scrollLeft!==ox){done=true;break;}}"
            "cur=cur.parentElement;}"
            "if(!done)(document.scrollingElement||document.documentElement).scrollBy(dx,dy);}";
        webkit_web_view_call_async_javascript_function(orb_host.web, js, -1, g_variant_dict_end(&args),
                                                       NULL, NULL, NULL, NULL, NULL);
        return;
    }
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
