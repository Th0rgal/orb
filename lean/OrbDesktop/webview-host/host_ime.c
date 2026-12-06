/* IME for the web view. LeanUI's text-input-v3 batches (ORB_WV_IN_IME_*) become the signals of the
 * web view's input method context; WebKit's editable focus and caret go back to LeanUI as
 * __leanui_ime messages, which enable text-input-v3 and place the candidate window. */
#include "host.h"
#include <string.h>

typedef struct { WebKitInputMethodContext parent; } OrbIme;
typedef struct { WebKitInputMethodContextClass parent; } OrbImeClass;
G_DEFINE_TYPE(OrbIme, orb_ime, WEBKIT_TYPE_INPUT_METHOD_CONTEXT)

static OrbIme *ime;
static char *preedit, *surrounding; /* surrounding: text around the caret, cursor at byte `caret` */
static guint preedit_cursor, caret;
static gint64 model_until; /* after a commit, until then: reports that disagree with it are stale */
static int focused, area[4];
static unsigned session; /* counts focus-ins: each field is its own IME session */

/* A new field (focus change) or a reset ends what the model knew about the old one. */
static void forget(void) {
    g_clear_pointer(&surrounding, g_free);
    caret = 0, model_until = 0;
}

static void send_state(void) {
    char *json = g_strdup_printf("{\"command\":\"__leanui_ime\",\"args\":{\"focus\":%d,\"session\":%u,\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d}}",
                                 focused, session, area[0], area[1], area[2], area[3]);
    orb_host_send(ORB_WV_MESSAGE, json, strlen(json), NULL, 0, NULL, 0);
    g_free(json);
}

static void get_preedit(WebKitInputMethodContext *c, gchar **text, GList **underlines, guint *cursor) {
    (void)c;
    const char *p = preedit ? preedit : "";
    if (text) *text = g_strdup(p);
    if (underlines)
        *underlines = *p ? g_list_prepend(NULL, webkit_input_method_underline_new(0, (guint)g_utf8_strlen(p, -1))) : NULL;
    if (cursor) *cursor = preedit_cursor;
}

/* Keys reach WebKit as key events; composition comes from the compositor's IME separately. */
static gboolean filter_key_event(WebKitInputMethodContext *c, gpointer e) { (void)c, (void)e; return FALSE; }
static void focus_in(WebKitInputMethodContext *c) { (void)c, forget(), focused = 1, session++, send_state(); }
static void focus_out(WebKitInputMethodContext *c) { (void)c, forget(), focused = 0, send_state(); }

static void cursor_area(WebKitInputMethodContext *c, int x, int y, int w, int h) {
    (void)c;
    double f = (orb_host.wpe_scale > 0.0 && orb_host.scale > 0.0) ? (orb_host.scale / orb_host.wpe_scale) : 1.0;
    int lx = (int)(x / f + 0.5), ly = (int)(y / f + 0.5), lw = (int)(w / f + 0.5), lh = (int)(h / f + 0.5);
    if (area[0] == lx && area[1] == ly && area[2] == lw && area[3] == lh) return;
    area[0] = lx, area[1] = ly, area[2] = lw, area[3] = lh;
    if (focused) send_state();
}

static void notify_surrounding(WebKitInputMethodContext *c, const gchar *text, guint len, guint cursor, guint sel) {
    (void)c, (void)sel;
    /* WebKit reports lag a step or two behind (seen on x86_64): one from before the last commit must
     * not replace the text that commit produced. */
    gboolean same = surrounding && cursor == caret && len == strlen(surrounding) &&
                    (len == 0 || memcmp(text, surrounding, len) == 0);
    if (model_until && g_get_monotonic_time() < model_until && !same) return;
    model_until = 0;
    g_free(surrounding);
    surrounding = g_strndup(text ? text : "", len);
    caret = MIN(cursor, (guint)strlen(surrounding));
}

static void reset(WebKitInputMethodContext *c) {
    (void)c;
    g_clear_pointer(&preedit, g_free);
    preedit_cursor = 0;
    forget();
}

static void orb_ime_class_init(OrbImeClass *k) {
    WebKitInputMethodContextClass *c = WEBKIT_INPUT_METHOD_CONTEXT_CLASS(k);
    c->get_preedit = get_preedit;
    c->filter_key_event = filter_key_event;
    c->notify_focus_in = focus_in;
    c->notify_focus_out = focus_out;
    c->notify_cursor_area = cursor_area;
    c->notify_surrounding = notify_surrounding;
    c->reset = reset;
}
static void orb_ime_init(OrbIme *self) { (void)self; }

/* UTF-16 length of `n` bytes of `s` (text-input-v3 counts bytes, WebKit UTF-16 units). */
static guint utf16_units(const char *s, glong n) {
    glong units = 0;
    gunichar2 *u = g_utf8_to_utf16(s, n, NULL, &units, NULL);
    g_free(u);
    return u ? (guint)units : (guint)n;
}

void orb_ime_attach(WebKitWebView *web) {
    ime = g_object_new(orb_ime_get_type(), NULL);
    webkit_web_view_set_input_method_context(web, WEBKIT_INPUT_METHOD_CONTEXT(ime));
}

void orb_ime_input(uint32_t kind, uint32_t a, uint32_t b, const char *text, size_t len) {
    if (!ime) return;
    char *s = g_utf8_make_valid(text, (gssize)len);
    if (kind == ORB_WV_IN_IME_COMMIT) {
        /* a bytes before the caret and b after, measured in the surrounding text when known. That
         * text follows each commit here too, since WebKit may report it only later. */
        GString *t = g_string_new(surrounding ? surrounding : "");
        guint db = MIN(a, caret), da = MIN(b, (guint)t->len - caret);
        if (a || b) {
            guint before = utf16_units(t->str + caret - db, db) + (a - db), after = utf16_units(t->str + caret, da) + (b - da);
            g_signal_emit_by_name(ime, "delete-surrounding", -(gint)before, before + after);
        }
        if (*s) g_signal_emit_by_name(ime, "committed", s);
        g_string_erase(t, caret - db, db + da);
        g_string_insert(t, caret - db, s);
        caret += (guint)strlen(s) - db;
        g_free(surrounding);
        surrounding = g_string_free(t, FALSE);
        model_until = g_get_monotonic_time() + 500 * 1000;
    } else if (kind == ORB_WV_IN_IME_PREEDIT) {
        int was = preedit && *preedit, now = *s != '\0';
        if (!was && !now) return g_free(s);
        g_free(preedit);
        preedit = s, s = NULL;
        preedit_cursor = (guint)g_utf8_pointer_to_offset(preedit, preedit + MIN(a, (uint32_t)strlen(preedit)));
        if (!was) g_signal_emit_by_name(ime, "preedit-started");
        g_signal_emit_by_name(ime, "preedit-changed");
        if (!now) g_signal_emit_by_name(ime, "preedit-finished");
    }
    g_free(s);
}
