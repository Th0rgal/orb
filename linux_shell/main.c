/* linux_shell/main.c — Hardened GTK3 + WebKitGTK 4.1 shell for Orb (<= 220 LOC). */
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
#include <errno.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/prctl.h>
#include <sys/syscall.h>
#endif
#include "gtk_chrome.h"
#include "../lean/OrbDesktop/webview-host/orb_init_script.h"
#if defined(ORB_HAS_WEBKITGTK)
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>
#endif
char *orb_json_escape_string(const char *s) {
    if (!s) { s = ""; }
    size_t len = strlen(s), j = 0; char *out = len <= 4096 ? malloc(len * 6 + 4) : NULL; if (!out) { return NULL; }
    out[j++] = '"'; for (size_t i = 0; i < len; ++i) { unsigned char c = (unsigned char)s[i]; if (c == '"' || c == '\\') { out[j++] = '\\'; out[j++] = (char)c; } else if (c < 0x20 || c == 0x7F) { j += (size_t)snprintf(out + j, 8, "\\u%04x", c); } else { out[j++] = (char)c; } }
    return out[j++] = '"', out[j] = '\0', out;
}
static int parse_valid_port(const char *s, unsigned *out_port) {
    if (!s || !*s) return 0;
    unsigned v = 0;
    for (const char *p = s; *p; ++p) if (*p < '0' || *p > '9' || (v = v * 10u + (unsigned)(*p - '0')) > 65535u) return 0;
    return v >= 1024u ? (*out_port = v, 1) : 0;
}
/* Each window owns its loopback daemon and per-launch secret; avoid port collisions. */
static unsigned pick_free_rpc_port(unsigned preferred) {
    struct sockaddr_in addr = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK), .sin_port = htons((uint16_t)preferred) };
    socklen_t len = sizeof(addr);
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return 0;
    if (preferred && bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) return close(fd), preferred;
    addr.sin_port = 0;
    int ok = bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0 && getsockname(fd, (struct sockaddr *)&addr, &len) == 0;
    return close(fd), ok ? ntohs(addr.sin_port) : 0;
}
static int gen_csprng_hex(char out_hex[65]) {
    unsigned char raw[32]; int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC); if (fd < 0) return -1;
    for (size_t got = 0; got < sizeof(raw); ) { ssize_t n = read(fd, raw + got, sizeof(raw) - got); if (n < 0 && errno == EINTR) continue; if (n <= 0) return close(fd), -1; got += (size_t)n; }
    close(fd); static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < 32; ++i) { out_hex[i * 2] = hex[(raw[i] >> 4) & 0x0F]; out_hex[i * 2 + 1] = hex[raw[i] & 0x0F]; }
    return out_hex[64] = '\0', 0;
}
static int is_confined_shell_uri(const char *u) {
    if (!u || !*u) return 0;
    if (strncmp(u, "file:///", 8) == 0 || strcmp(u, "about:blank") == 0) return 1;
    const char *sc = strncmp(u, "orb://localhost", 15) == 0 ? u + 15 : (strncmp(u, "tauri://localhost", 17) == 0 ? u + 17 : NULL);
    if (sc) return *sc == '\0' || *sc == '/' || *sc == '?' || *sc == '#';
    const char *rest = strncmp(u, "http://127.0.0.1", 16) == 0 ? u + 16 : (strncmp(u, "http://localhost", 16) == 0 ? u + 16 : NULL);
    if (!rest) return 0;
    if (*rest == ':') {
        if (*++rest < '1' || *rest > '9') return 0;
        for (unsigned p = 0; *rest >= '0' && *rest <= '9'; ) if ((p = p * 10u + (unsigned)(*rest++ - '0')) > 65535u) return 0;
    }
    return *rest == '\0' || *rest == '/' || *rest == '?' || *rest == '#';
}
static char *build_init_script(unsigned port, const char *token, int native_chrome) {
    char *tok_lit = orb_json_escape_string(token); if (!tok_lit) return NULL;
    const char *nc_js = native_chrome ? ORB_INIT_SCRIPT_NATIVE_CHROME : "";
    size_t need = sizeof(ORB_INIT_SCRIPT_TMPL) + strlen(tok_lit) + strlen(nc_js) + 64; char *buf = malloc(need);
    if (buf) snprintf(buf, need, ORB_INIT_SCRIPT_TMPL, nc_js, port, port, tok_lit);
    return free(tok_lit), buf;
}
#if defined(ORB_HAS_WEBKITGTK)
static void on_uri_scheme(WebKitURISchemeRequest *req, gpointer ud) {
    const char *dist = (const char *)ud, *uri = webkit_uri_scheme_request_get_uri(req), *p = webkit_uri_scheme_request_get_path(req);
    if (!dist || !dist[0] || !is_confined_shell_uri(uri)) { GError *e = g_error_new_literal(G_IO_ERROR, G_IO_ERROR_PERMISSION_DENIED, "denied"); webkit_uri_scheme_request_finish_error(req, e); g_error_free(e); return; }
    while (p && *p == '/') ++p;
    char cand[PATH_MAX], real[PATH_MAX]; snprintf(cand, sizeof(cand), "%s/%s", dist, (p && *p) ? p : "index.html");
    if (!realpath(cand, real) && (!p || !strchr(p, '.'))) snprintf(cand, sizeof(cand), "%s/index.html", dist);
    size_t rl = strlen(dist);
    if (!realpath(cand, real) || strncmp(real, dist, rl) != 0 || (real[rl] != '/' && real[rl] != '\0')) { GError *e = g_error_new_literal(G_IO_ERROR, G_IO_ERROR_NOT_FOUND, "missing"); webkit_uri_scheme_request_finish_error(req, e); g_error_free(e); return; }
    GFile *gf = g_file_new_for_path(real); GFileInfo *fi = g_file_query_info(gf, G_FILE_ATTRIBUTE_STANDARD_SIZE, 0, NULL, NULL); GFileInputStream *st = g_file_read(gf, NULL, NULL);
    if (!st) { if (fi) g_object_unref(fi); g_object_unref(gf); GError *e = g_error_new_literal(G_IO_ERROR, G_IO_ERROR_NOT_FOUND, "unreadable"); webkit_uri_scheme_request_finish_error(req, e); g_error_free(e); return; }
    const char *ext = strrchr(real, '.'), *mime = !ext ? "application/octet-stream" : strcmp(ext, ".html") == 0 ? "text/html; charset=utf-8" : (strcmp(ext, ".js") == 0 || strcmp(ext, ".mjs") == 0) ? "text/javascript" : strcmp(ext, ".css") == 0 ? "text/css" : strcmp(ext, ".wasm") == 0 ? "application/wasm" : strcmp(ext, ".svg") == 0 ? "image/svg+xml" : strcmp(ext, ".json") == 0 ? "application/json" : NULL;
    gchar *guess = mime ? NULL : g_content_type_guess(real, NULL, 0, NULL);
    webkit_uri_scheme_request_finish(req, G_INPUT_STREAM(st), fi ? g_file_info_get_size(fi) : -1, mime ? mime : (guess ? guess : "application/octet-stream"));
    g_free(guess); if (fi) g_object_unref(fi); g_object_unref(st); g_object_unref(gf);
}
static void on_zoom_begin(GtkGesture *g, GdkEventSequence *seq, gpointer ud) {
    gtk_gesture_set_state(g, GTK_EVENT_SEQUENCE_CLAIMED);
    if (!seq) return;
    double x = 0, y = 0; gtk_gesture_get_bounding_box_center(g, &x, &y);
    char js[160]; snprintf(js, sizeof(js), "window.__ORB_PINCH__&&window.__ORB_PINCH__(0,%ld,%ld,10000,0,0)", (long)(x * 16.0), (long)(y * 16.0));
    webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(ud), js, -1, NULL, NULL, NULL, NULL, NULL);
}
static void on_zoom_scale(GtkGestureZoom *z, gdouble scale, gpointer ud) {
    GtkGesture *g = GTK_GESTURE(z); gtk_gesture_set_state(g, GTK_EVENT_SEQUENCE_CLAIMED);
    if (!gtk_gesture_get_last_updated_sequence(g)) return;
    double x = 0, y = 0; gtk_gesture_get_bounding_box_center(g, &x, &y);
    char js[160]; snprintf(js, sizeof(js), "window.__ORB_PINCH__&&window.__ORB_PINCH__(1,%ld,%ld,%ld,0,0)", (long)(x * 16.0), (long)(y * 16.0), (long)(scale * 10000.0));
    webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(ud), js, -1, NULL, NULL, NULL, NULL, NULL);
}
static gboolean on_wv_event(GtkWidget *wv, GdkEvent *ev, gpointer ud) {
    (void)ud; guint *st = (ev->type == GDK_KEY_PRESS || ev->type == GDK_KEY_RELEASE) ? &ev->key.state : (ev->type == GDK_BUTTON_PRESS || ev->type == GDK_BUTTON_RELEASE) ? &ev->button.state : (ev->type == GDK_SCROLL) ? &ev->scroll.state : NULL;
    if (st && (ev->type == GDK_KEY_PRESS || ev->type == GDK_KEY_RELEASE) && (*st & GDK_CONTROL_MASK) && (*st & (GDK_SUPER_MASK | GDK_MOD4_MASK)) && !(*st & GDK_MOD1_MASK)) { guint k = gdk_keyval_to_lower(ev->key.keyval); if (k == GDK_KEY_a || k == GDK_KEY_c || k == GDK_KEY_v || k == GDK_KEY_x || k == GDK_KEY_z) *st &= ~(guint)(GDK_SUPER_MASK | GDK_MOD4_MASK | GDK_META_MASK); }
    if (st && (*st & (GDK_SUPER_MASK | GDK_MOD4_MASK)) && !(*st & GDK_CONTROL_MASK)) *st |= GDK_META_MASK;
    if (ev->type != GDK_TOUCHPAD_PINCH) return FALSE;
    const GdkEventTouchpadPinch *p = &ev->touchpad_pinch;
    if (p->phase == GDK_TOUCHPAD_GESTURE_PHASE_BEGIN || p->phase == GDK_TOUCHPAD_GESTURE_PHASE_UPDATE) {
        char js[160]; snprintf(js, sizeof(js), "window.__ORB_PINCH__&&window.__ORB_PINCH__(%d,%ld,%ld,%ld,%ld,%ld)", (int)p->phase, (long)(p->x * 16.0), (long)(p->y * 16.0), (long)(p->scale * 10000.0), (long)(p->dx * 16.0), (long)(p->dy * 16.0));
        webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(wv), js, -1, NULL, NULL, NULL, NULL, NULL);
    }
    return TRUE;
}
static int orb_debug_enabled(void) { const char *d = getenv("ORB_DEBUG"); return d && *d && strcmp(d, "0") != 0; }
static void on_win_active(GObject *w, GParamSpec *p, gpointer ud) { (void)p; webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(ud), gtk_window_is_active(GTK_WINDOW(w)) ? "document.documentElement&&(document.documentElement.dataset.windowFocused='true')" : "document.documentElement&&(document.documentElement.dataset.windowFocused='false')", -1, NULL, NULL, NULL, NULL, NULL); }
static gboolean on_context_menu(void) { return orb_debug_enabled() ? FALSE : TRUE; } /* Orb draws its own menus; allow Inspector when ORB_DEBUG=1. */
static gboolean on_decide_policy(WebKitWebView *wv, WebKitPolicyDecision *dec, WebKitPolicyDecisionType dtype, gpointer ud) {
    (void)ud;
    if (dtype == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION || dtype == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
        const char *uri = webkit_uri_request_get_uri(webkit_navigation_action_get_request(webkit_navigation_policy_decision_get_navigation_action(WEBKIT_NAVIGATION_POLICY_DECISION(dec))));
        if (dtype == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION || !is_confined_shell_uri(uri)) return webkit_policy_decision_ignore(dec), TRUE;
        const char *cur = webkit_web_view_get_uri(wv);
        if (cur && strncmp(cur, "http://127.0.0.1:", 17) == 0 && (strncmp(uri, "tauri://localhost/", 18) == 0 || strncmp(uri, "orb://localhost/", 16) == 0)) return webkit_web_view_load_uri(wv, uri), webkit_policy_decision_ignore(dec), TRUE;
    }
    return FALSE;
}
#endif
int main(int argc, char **argv) {
    unsigned port = 19479; const char *port_env = getenv("ORB_LOCALD_PORT"), *nc_env = getenv("ORB_NATIVE_CHROME");
    const int account_form = argc > 1 && !strcmp(argv[1], "--account-settings");
#ifdef ORB_LEANUI_HOST
    const int native_chrome = 1;
    (void)nc_env;
#else
    const int native_chrome = !account_form && (!nc_env || (strcmp(nc_env, "0") != 0 && strcmp(nc_env, "false") != 0));
#endif
    if (port_env && *port_env) { if (!parse_valid_port(port_env, &port)) return fprintf(stderr, "orb-linux-shell: invalid ORB_LOCALD_PORT\n"), 1; }
    else if (!(port = pick_free_rpc_port(account_form ? 0 : port))) return 1;
    if (account_form && port_env && *port_env && !(port = pick_free_rpc_port(0))) return 1;
    char eph_tok[65], *init_js = NULL; const char *token = account_form ? NULL : getenv("ORB_LOCALD_TOKEN");
    if (!token || strlen(token) < 32 || strcmp(token, "orb-locald-default-token") == 0) { if (gen_csprng_hex(eph_tok) != 0) return 1; token = eph_tok; }
    if (!(init_js = build_init_script(port, token, native_chrome))) return 1;
    if (argc > 1 && strcmp(argv[1], "--self-test") == 0) {
        char *nc_js = build_init_script(port, token, 1), *legacy_js = build_init_script(port, token, 0);
        int ok = nc_js && legacy_js && strstr(nc_js, "__ORB_NATIVE_CHROME__ = true") && strstr(nc_js, "__ORB_NATIVE_SYNC_BRIDGE__ = true") && !strstr(legacy_js, "__ORB_NATIVE_CHROME__ = true") && orb_gtk_chrome_self_test() && strstr(init_js, "__ORB_DESKTOP__") && strstr(init_js, "dataset.platform = 'linux'") && strstr(init_js, "__ORB_EMIT__") && strstr(init_js, "__ORB_PINCH__") && strstr(init_js, "/__orb_events") && strstr(init_js, "chanSeq") && strstr(init_js, "drain([b.result])") && !strstr(init_js, "setInterval") && strstr(init_js, "const _fetch = window.fetch.bind(window)") && is_confined_shell_uri("orb://localhost/") && is_confined_shell_uri("tauri://localhost/") && !is_confined_shell_uri("orb://evil.example/") && is_confined_shell_uri("http://127.0.0.1:1430") && is_confined_shell_uri("http://localhost/") && !is_confined_shell_uri("http://127.0.0.1:80@evil.com/") && !is_confined_shell_uri("https://evil.example");
        return free(legacy_js), free(nc_js), free(init_js), ok ? (printf("orb-linux-shell self-test: ok\n"), 0) : 1;
    }
    pid_t parent_pid = getpid(), locald_pid = -1; const char *locald_bin = getenv("ORB_LOCALD_BIN");
    if (locald_bin && *locald_bin && (locald_pid = fork()) == 0) {
#ifdef __linux__
        prctl(PR_SET_PDEATHSIG, SIGTERM);
        if (getppid() != parent_pid) _exit(0);
#ifdef SYS_close_range
        if (syscall(SYS_close_range, 3u, ~0u, 0u) != 0)
#endif
        { long mx = sysconf(_SC_OPEN_MAX); for (int fd = 3; fd < (mx > 0 && mx <= 4096 ? (int)mx : 4096); ++fd) close(fd); }
#endif
        static const char *const keep[] = { "HOME", "PATH", "TMPDIR", "USER", "LANG", "XDG_RUNTIME_DIR", "XDG_DATA_HOME", "XDG_DATA_DIRS", "XDG_CONFIG_HOME", "XDG_CONFIG_DIRS", "XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP", "XDG_SESSION_TYPE", "BROWSER", "HF_HUB_CACHE", "ORB_STATE_DIR", "ORB_SIGNER_BIN", "ORB_APPROVAL_KEY_PATH", "SSL_CERT_FILE", "SSL_CERT_DIR", "NIX_SSL_CERT_FILE", "DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY", "ORB_VOICE_FAKE", "ORB_VOICE_WORKER", "ORB_VOICE_PYTHON", "ORB_VOICE_MODEL_DIR", "ORB_VOICE_SOCKET", "VOICED_SOCKET", "VOICED_HOME", "VOICED_COHERE_LIB", "VK_ICD_FILENAMES", "VK_DRIVER_FILES" };
        enum { KEEP_N = sizeof(keep) / sizeof(keep[0]) }; static char kv[KEEP_N][32768]; char pkv[40], ppkv[40], tkv[4200], *envp[KEEP_N + 4]; size_t n = 0;
        snprintf(pkv, sizeof(pkv), "ORB_LOCALD_PORT=%u", port); envp[n++] = pkv; snprintf(ppkv, sizeof(ppkv), "ORB_PARENT_PID=%ld", (long)parent_pid); envp[n++] = ppkv; snprintf(tkv, sizeof(tkv), "ORB_LOCALD_TOKEN=%s", token); envp[n++] = tkv;
        for (size_t i = 0; i < KEEP_N; ++i) { const char *v = getenv(keep[i]); if (v && (size_t)snprintf(kv[i], sizeof(kv[i]), "%s=%s", keep[i], v) < sizeof(kv[i])) envp[n++] = kv[i]; }
        envp[n] = NULL; execle(locald_bin, locald_bin, (char *)NULL, envp); _exit(127);
    }
#if defined(ORB_HAS_WEBKITGTK)
    static char dist[PATH_MAX]; const char *dist_env = getenv("ORB_DIST_DIR"); if (!dist_env || !*dist_env) dist_env = getenv("ORB_UI_ROOT"); if (!dist_env || !*dist_env || !realpath(dist_env, dist)) dist[0] = '\0';
    g_set_prgname("orb-desktop"); g_setenv("GTK_USE_PORTAL", "1", FALSE); gtk_init(&argc, &argv);
    GtkSettings *gs = gtk_settings_get_default(); gint xft_dpi = -1; if (gs && (g_object_get(gs, "gtk-xft-dpi", &xft_dpi, NULL), xft_dpi <= 0)) g_object_set(gs, "gtk-xft-dpi", 96 * 1024, NULL);
    GtkWidget *win = gtk_window_new(GTK_WINDOW_TOPLEVEL); GdkScreen *scr = gtk_widget_get_screen(win);
    gtk_window_set_default_icon_name("orb"); gtk_window_set_title(GTK_WINDOW(win), "Orb"); gtk_window_set_default_size(GTK_WINDOW(win), 1470, 923);
    if (scr && gdk_screen_get_resolution(scr) <= 0.0) gdk_screen_set_resolution(scr, 96.0);
    GdkVisual *rgba = (scr && gdk_screen_is_composited(scr)) ? gdk_screen_get_rgba_visual(scr) : NULL;
    if (rgba) { gtk_widget_set_visual(win, rgba); gtk_widget_set_app_paintable(win, TRUE); GtkCssProvider *wc = gtk_css_provider_new(); gtk_css_provider_load_from_data(wc, "window,window.background{background-color:rgba(0,0,0,0);background-image:none;}", -1, NULL); gtk_style_context_add_provider_for_screen(scr, GTK_STYLE_PROVIDER(wc), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION); g_object_unref(wc); }
    GdkGeometry geom = { .min_width = 720, .min_height = 480 }; gtk_window_set_geometry_hints(GTK_WINDOW(win), NULL, &geom, GDK_HINT_MIN_SIZE); g_signal_connect(win, "destroy", G_CALLBACK(gtk_main_quit), NULL);
    WebKitMemoryPressureSettings *mp = webkit_memory_pressure_settings_new(); webkit_memory_pressure_settings_set_memory_limit(mp, 512); webkit_memory_pressure_settings_set_conservative_threshold(mp, 0.35); webkit_memory_pressure_settings_set_strict_threshold(mp, 0.60); webkit_memory_pressure_settings_set_kill_threshold(mp, 0.0); webkit_website_data_manager_set_memory_pressure_settings(mp);
    WebKitWebContext *ctx = account_form ? webkit_web_context_new_ephemeral() : g_object_new(WEBKIT_TYPE_WEB_CONTEXT, "memory-pressure-settings", mp, NULL); webkit_memory_pressure_settings_free(mp); webkit_web_context_set_cache_model(ctx, WEBKIT_CACHE_MODEL_DOCUMENT_BROWSER);
    WebKitSecurityManager *sm = webkit_web_context_get_security_manager(ctx);
    for (int i = 0; i < 2; ++i) { const char *sc = i ? "orb" : "tauri"; webkit_web_context_register_uri_scheme(ctx, sc, on_uri_scheme, dist, NULL); webkit_security_manager_register_uri_scheme_as_secure(sm, sc); webkit_security_manager_register_uri_scheme_as_cors_enabled(sm, sc); }
    static const gchar *const allow_list[] = { "http://127.0.0.1/*", "http://localhost/*", "orb://localhost/*", "tauri://localhost/*", "file:///*", NULL };
    WebKitUserContentManager *ucm = webkit_user_content_manager_new();
    WebKitUserScript *script = webkit_user_script_new(init_js, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME, WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, allow_list, NULL); webkit_user_content_manager_add_script(ucm, script); webkit_user_script_unref(script);
    WebKitUserStyleSheet *idle_css = webkit_user_style_sheet_new("html[data-window-focused=\"false\"] *,html[data-window-focused=\"false\"] *::before,html[data-window-focused=\"false\"] *::after{animation-play-state:paused !important;transition:none !important;caret-color:transparent !important;}", WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES, WEBKIT_USER_STYLE_LEVEL_USER, allow_list, NULL); webkit_user_content_manager_add_style_sheet(ucm, idle_css); webkit_user_style_sheet_unref(idle_css);
    GtkWidget *wv = g_object_new(WEBKIT_TYPE_WEB_VIEW, "web-context", ctx, "user-content-manager", ucm, NULL); g_object_unref(ctx);
    WebKitSettings *wks = webkit_web_view_get_settings(WEBKIT_WEB_VIEW(wv)); webkit_settings_set_hardware_acceleration_policy(wks, WEBKIT_HARDWARE_ACCELERATION_POLICY_ALWAYS); g_object_set(wks, "enable-media-stream", TRUE, "enable-webaudio", TRUE, "media-playback-requires-user-gesture", FALSE, NULL);
    if (orb_debug_enabled()) g_object_set(wks, "enable-developer-extras", TRUE, "enable-write-console-messages-to-stdout", TRUE, NULL);
#if WEBKIT_CHECK_VERSION(2, 42, 0)
    WebKitFeatureList *fl = webkit_settings_get_all_features();
    for (gsize i = 0, fn = fl ? webkit_feature_list_get_length(fl) : 0; i < fn; ++i) { WebKitFeature *f = webkit_feature_list_get(fl, i); if (f && strcmp(webkit_feature_get_identifier(f), "CSSCornerShape") == 0) webkit_settings_set_feature_enabled(wks, f, TRUE); }
    if (fl) webkit_feature_list_unref(fl);
#endif
    const GdkRGBA bg = rgba ? (GdkRGBA){ 0, 0, 0, 0 } : (GdkRGBA){ 0.078, 0.078, 0.078, 1 }; webkit_web_view_set_background_color(WEBKIT_WEB_VIEW(wv), &bg);
    GtkGesture *zg = gtk_gesture_zoom_new(wv); gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(zg), GTK_PHASE_CAPTURE);
    g_signal_connect(zg, "begin", G_CALLBACK(on_zoom_begin), wv); g_signal_connect(zg, "scale-changed", G_CALLBACK(on_zoom_scale), wv); g_object_set_data_full(G_OBJECT(wv), "orb-zg", zg, g_object_unref);
    g_signal_connect(win, "notify::is-active", G_CALLBACK(on_win_active), wv); g_signal_connect(wv, "event", G_CALLBACK(on_wv_event), NULL); g_signal_connect(wv, "decide-policy", G_CALLBACK(on_decide_policy), NULL); g_signal_connect(wv, "context-menu", G_CALLBACK(on_context_menu), NULL);
    gtk_container_add(GTK_CONTAINER(win), native_chrome ? orb_gtk_chrome_wrap(win, wv, ucm, port, token) : wv); g_object_unref(ucm);
    const char *url = getenv("ORB_DEV_URL"), *scheme = getenv("ORB_URI_SCHEME");
    const char *start_uri = (url && is_confined_shell_uri(url)) ? url : (dist[0] ? ((scheme && strcmp(scheme, "orb") == 0) ? "orb://localhost/" : "tauri://localhost/") : "http://127.0.0.1:1430");
    g_autofree char *account_uri = account_form ? g_strconcat(start_uri, "#account-settings", NULL) : NULL;
    webkit_web_view_load_uri(WEBKIT_WEB_VIEW(wv), account_uri ? account_uri : start_uri); gtk_widget_show_all(win); gtk_main();
#else
    (void)argc; (void)argv;
#endif
    free(init_js); if (locald_pid > 0) { kill(locald_pid, SIGTERM); waitpid(locald_pid, NULL, 0); }
    return 0;
}
