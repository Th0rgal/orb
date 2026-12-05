/* Input from LeanUI (ORB_WV_INPUT) turned into WPEPlatform events on the view. */
#include "host.h"
#include <math.h>

static guint wpe_button(uint32_t b) {
    switch (b) {
    case 0x110: return WPE_BUTTON_PRIMARY; /* evdev BTN_LEFT */
    case 0x111: return WPE_BUTTON_SECONDARY;
    case 0x112: return WPE_BUTTON_MIDDLE;
    default: return b ? b : WPE_BUTTON_PRIMARY;
    }
}

/* Last pointer position (logical px) and held button modifier bits (needed by WPE for drag-select). */
static double pointer_x, pointer_y;
static WPEModifiers pointer_buttons;

/* Coalesce high-frequency touchpad scroll events so at most one JS scroll dispatch is in flight
 * at a time; queued deltas accumulate without loss and flush immediately on completion.
 * Also provide smooth 120 Hz kinetic deceleration after a multi-frame touchpad gesture ends. */
static int scroll_inflight;
static double scroll_dx, scroll_dy;
static guint32 scroll_mods;
static double kinetic_vx, kinetic_vy; /* logical px / ms */
static gint64 scroll_last_us, kinetic_last_us;
static int scroll_gesture_ticks;
static guint kinetic_timer_id;

static void stop_kinetic(void) {
    if (kinetic_timer_id) { g_source_remove(kinetic_timer_id); kinetic_timer_id = 0; }
    kinetic_vx = kinetic_vy = 0.0;
    scroll_gesture_ticks = 0;
}

static void flush_scroll(void);

static gboolean on_kinetic_tick(gpointer data) {
    (void)data;
    gint64 now = g_get_monotonic_time();
    if (now - scroll_last_us < 28000) { kinetic_last_us = now; return G_SOURCE_CONTINUE; }
    if (scroll_gesture_ticks < 2) { kinetic_timer_id = 0; kinetic_vx = kinetic_vy = 0.0; scroll_gesture_ticks = 0; return G_SOURCE_REMOVE; }
    double dt_ms = (now - kinetic_last_us) / 1000.0;
    kinetic_last_us = now;
    if (dt_ms <= 0.0 || dt_ms > 100.0) dt_ms = 8.0;
    double decay = exp(-dt_ms / 240.0);
    double step_x = kinetic_vx * dt_ms, step_y = kinetic_vy * dt_ms;
    kinetic_vx *= decay; kinetic_vy *= decay;
    if (hypot(kinetic_vx, kinetic_vy) < 0.03) { kinetic_timer_id = 0; kinetic_vx = kinetic_vy = 0.0; scroll_gesture_ticks = 0; return G_SOURCE_REMOVE; }
    scroll_dx += step_x; scroll_dy += step_y;
    flush_scroll();
    return G_SOURCE_CONTINUE;
}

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
        "const c=window.__orbWpeScrollCache||(window.__orbWpeScrollCache={x:-1,y:-1,t:0,el:null,sc:null,ct:false});"
        "const now=performance.now();"
        "const same=c.el&&c.el.isConnected&&Math.abs(c.x-x)<2&&Math.abs(c.y-y)<2&&now-c.t<150;"
        "const el=same?c.el:(document.elementFromPoint(x,y)||document.documentElement);"
        "const ev=new WheelEvent('wheel',{bubbles:true,cancelable:true,clientX:x,clientY:y,deltaX:dx,deltaY:dy,"
        "deltaMode:0,ctrlKey:!!(m&1),shiftKey:!!(m&2),altKey:!!(m&4),metaKey:!!(m&8)});"
        "if(!el.dispatchEvent(ev))return;"
        "const can=(n,dx,dy)=>{if(!n)return 0;"
        "const y=dy&&(dy<0?n.scrollTop>0:n.scrollTop+n.clientHeight<n.scrollHeight-1)?1:0;"
        "const x=dx&&(dx<0?n.scrollLeft>0:n.scrollLeft+n.clientWidth<n.scrollWidth-1)?2:0;return y|x;};"
        "if(same&&c.sc&&c.sc.isConnected){const f=can(c.sc,dx,dy);"
        "if(f){c.t=now;c.sc.scrollBy({left:(f&2)?dx:0,top:(f&1)?dy:0,behavior:'instant'});return;}"
        "if(c.ct){c.t=now;return;}}"
        "let cur=el,sc=null,ct=false;"
        "while(cur&&cur!==document.documentElement&&cur!==document.body){"
        "const cs=getComputedStyle(cur);"
        "const oy=cs.overflowY,ox=cs.overflowX;"
        "const sy=(oy==='auto'||oy==='scroll'||oy==='overlay')&&cur.scrollHeight>cur.clientHeight+1;"
        "const sx=(ox==='auto'||ox==='scroll'||ox==='overlay')&&cur.scrollWidth>cur.clientWidth+1;"
        "const f=can(cur,sx?dx:0,sy?dy:0);"
        "const b=(sy&&dy&&(cs.overscrollBehaviorY==='contain'||cs.overscrollBehaviorY==='none'))||"
        "(sx&&dx&&(cs.overscrollBehaviorX==='contain'||cs.overscrollBehaviorX==='none'));"
        "if(f){sc=cur;ct=b;cur.scrollBy({left:(f&2)?dx:0,top:(f&1)?dy:0,behavior:'instant'});break;}"
        "if(b){sc=cur;ct=true;break;}"
        "cur=cur.parentElement;}"
        "if(!sc){sc=document.scrollingElement||document.documentElement;sc.scrollBy({left:dx,top:dy,behavior:'instant'});}"
        "c.x=x;c.y=y;c.t=now;c.el=el;c.sc=sc;c.ct=ct;});"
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
    case ORB_WV_IN_MOVE: {
        double dx = x - pointer_x, dy = y - pointer_y;
        pointer_x = x, pointer_y = y;
        e = wpe_event_pointer_move_new(WPE_EVENT_POINTER_MOVE, v, WPE_INPUT_SOURCE_MOUSE, t, m | pointer_buttons, x, y, dx, dy);
        break;
    }
    case ORB_WV_IN_BUTTON: {
        guint btn = wpe_button(c & 0xffff), count = 0; /* WPE wants 0 on release */
        gboolean down = (c & 0x10000) != 0;
        WPEModifiers bbit = btn == WPE_BUTTON_PRIMARY ? WPE_MODIFIER_POINTER_BUTTON1
                          : btn == WPE_BUTTON_MIDDLE ? WPE_MODIFIER_POINTER_BUTTON2
                          : btn == WPE_BUTTON_SECONDARY ? WPE_MODIFIER_POINTER_BUTTON3 : 0;
        WPEModifiers ev_mods = m | pointer_buttons;
        stop_kinetic();
        if (down) pointer_buttons |= bbit;
        else pointer_buttons &= ~bbit;
        pointer_x = x, pointer_y = y;
        if (down) count = wpe_view_compute_press_count(v, x, y, btn, t);
        e = wpe_event_pointer_button_new(down ? WPE_EVENT_POINTER_DOWN : WPE_EVENT_POINTER_UP, v,
                                         WPE_INPUT_SOURCE_MOUSE, t, ev_mods, btn, x, y, count);
        break;
    }
    case ORB_WV_IN_SCROLL: {
        double dx = a / orb_host.scale, dy = b / orb_host.scale;
        gint64 now = g_get_monotonic_time();
        double dt_ms = scroll_last_us ? (now - scroll_last_us) / 1000.0 : 0.0;
        if (dt_ms >= 4.0 && dt_ms <= 120.0) {
            double vx = dx / dt_ms, vy = dy / dt_ms;
            /* Clamp extreme spikes; smooth velocity with EMA. */
            if (vx > 6.0) vx = 6.0; else if (vx < -6.0) vx = -6.0;
            if (vy > 6.0) vy = 6.0; else if (vy < -6.0) vy = -6.0;
            kinetic_vx = scroll_gesture_ticks ? (kinetic_vx * 0.45 + vx * 0.55) : vx;
            kinetic_vy = scroll_gesture_ticks ? (kinetic_vy * 0.45 + vy * 0.55) : vy;
            scroll_gesture_ticks++;
        } else if (dt_ms > 120.0 || scroll_last_us == 0) {
            kinetic_vx = kinetic_vy = 0.0;
            scroll_gesture_ticks = 1;
        }
        scroll_last_us = now;
        kinetic_last_us = now;
        if (!kinetic_timer_id && scroll_gesture_ticks >= 2) {
            kinetic_timer_id = g_timeout_add(8, on_kinetic_tick, NULL);
        }
        scroll_dx += dx;
        scroll_dy += dy;
        scroll_mods = (guint32)m;
        flush_scroll();
        return;
    }
    case ORB_WV_IN_KEY: {
        stop_kinetic();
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
        if (b && (m & WPE_MODIFIER_KEYBOARD_CONTROL) && !(m & (WPE_MODIFIER_KEYBOARD_ALT | WPE_MODIFIER_KEYBOARD_META))) {
            gboolean shift = (m & WPE_MODIFIER_KEYBOARD_SHIFT) != 0;
            if (!shift && (keyval == 'c' || keyval == 'C')) {
                webkit_web_view_execute_editing_command(orb_host.web, WEBKIT_EDITING_COMMAND_COPY);
                return;
            }
            if (!shift && (keyval == 'x' || keyval == 'X')) {
                webkit_web_view_execute_editing_command(orb_host.web, WEBKIT_EDITING_COMMAND_CUT);
                return;
            }
            if (keyval == 'v' || keyval == 'V') {
                orb_clipboard_sync();
                webkit_web_view_execute_editing_command(orb_host.web,
                    shift ? WEBKIT_EDITING_COMMAND_PASTE_AS_PLAIN_TEXT : WEBKIT_EDITING_COMMAND_PASTE);
                return;
            }
            if (!shift && (keyval == 'a' || keyval == 'A')) {
                webkit_web_view_execute_editing_command(orb_host.web, WEBKIT_EDITING_COMMAND_SELECT_ALL);
                return;
            }
            if (keyval == 'z' || keyval == 'Z') {
                webkit_web_view_execute_editing_command(orb_host.web,
                    shift ? WEBKIT_EDITING_COMMAND_REDO : WEBKIT_EDITING_COMMAND_UNDO);
                return;
            }
        }
        e = wpe_event_keyboard_new(b ? WPE_EVENT_KEYBOARD_KEY_DOWN : WPE_EVENT_KEYBOARD_KEY_UP, v,
                                   WPE_INPUT_SOURCE_KEYBOARD, t, m, keycode, keyval);
        break;
    }
    case ORB_WV_IN_IME_COMMIT:
    case ORB_WV_IN_IME_PREEDIT:
        orb_ime_input(kind, (uint32_t)a, (uint32_t)b, text, len);
        return;
    case ORB_WV_IN_FOCUS: {
        WPEToplevel *top = wpe_view_get_toplevel(v);
        if (top) wpe_toplevel_state_changed(top, a ? WPE_TOPLEVEL_STATE_ACTIVE : WPE_TOPLEVEL_STATE_NONE);
        if (a) { orb_clipboard_sync(); wpe_view_focus_in(v); }
        else { stop_kinetic(); pointer_buttons = 0; wpe_view_focus_out(v); }
        if (orb_host.web)
            webkit_web_view_evaluate_javascript(orb_host.web,
                a ? "document.documentElement&&(document.documentElement.dataset.windowFocused='true')"
                  : "document.documentElement&&(document.documentElement.dataset.windowFocused='false')",
                -1, NULL, NULL, NULL, NULL, NULL);
        return;
    }
    default:
        return;
    }
    wpe_view_event(v, e);
    wpe_event_unref(e);
}
