/* Shell mode of orb-webview-host (`--leanui-wpe`, docs/ui/leanui-wpe.md P3): the same web setup as
 * the GTK shell (linux_shell/main.c), on WPE. Enabled by ORB_UI_ROOT (or ORB_DIST_DIR):
 * - orb://localhost and tauri://localhost serve that directory, confined (realpath prefix check);
 * - the Tauri-compatible bridge (orb_init_script.h) is injected at document start, wired to the
 *   orb-locald at ORB_LOCALD_PORT with ORB_LOCALD_TOKEN (set by the LeanUI process);
 * - navigation stays on the shell's own origins (plus the dev server of ORB_DEV_URL) and new
 *   windows are refused; the GTK shell also trusts any loopback port and file://, this does not. */
#define _GNU_SOURCE
#include "host.h"
#include "orb_init_script.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The dev server's origin (`http://127.0.0.1:PORT` or `http://localhost:PORT` from ORB_DEV_URL),
 * empty when none is configured. */
static char dev_origin[64];

static void read_dev_origin(void) {
    const char *d = getenv("ORB_DEV_URL"), *rest = NULL;
    dev_origin[0] = '\0';
    if (d && !strncmp(d, "http://127.0.0.1:", 17)) rest = d + 17;
    else if (d && !strncmp(d, "http://localhost:", 17)) rest = d + 17;
    size_t digits = rest ? strspn(rest, "0123456789") : 0, n = rest ? (size_t)(rest - d) + digits : 0;
    if (digits == 0 || digits > 5 || n >= sizeof dev_origin) return;
    memcpy(dev_origin, d, n), dev_origin[n] = '\0';
}

static int has_origin(const char *u, const char *origin) {
    size_t n = strlen(origin);
    return n && strncmp(u, origin, n) == 0 && (u[n] == '\0' || u[n] == '/' || u[n] == '?' || u[n] == '#');
}

static int is_confined_shell_uri(const char *u) {
    if (!u || !*u) return 0;
    return !strcmp(u, "about:blank") || has_origin(u, "orb://localhost") || has_origin(u, "tauri://localhost") ||
           has_origin(u, dev_origin);
}

/* The UI's own file types; anything else falls back to g_content_type_guess. */
static const char *const mime_types[][2] = {
    {".html", "text/html; charset=utf-8"}, {".js", "text/javascript"}, {".mjs", "text/javascript"},
    {".css", "text/css"}, {".wasm", "application/wasm"}, {".svg", "image/svg+xml"}, {".json", "application/json"},
    {".map", "application/json"}, {".png", "image/png"}, {".jpg", "image/jpeg"}, {".jpeg", "image/jpeg"},
    {".gif", "image/gif"}, {".webp", "image/webp"}, {".ico", "image/x-icon"}, {".woff", "font/woff"},
    {".woff2", "font/woff2"}, {".ttf", "font/ttf"}, {".txt", "text/plain; charset=utf-8"},
};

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
    const char *ext = strrchr(real, '.'), *mime = NULL;
    for (size_t i = 0; ext && !mime && i < G_N_ELEMENTS(mime_types); i++)
        if (g_ascii_strcasecmp(ext, mime_types[i][0]) == 0) mime = mime_types[i][1];
    gchar *guess = mime ? NULL : g_content_type_guess(real, NULL, 0, NULL);
    webkit_uri_scheme_request_finish(req, G_INPUT_STREAM(st), fi ? g_file_info_get_size(fi) : -1, mime ? mime : (guess ? guess : "application/octet-stream"));
    g_free(guess); if (fi) g_object_unref(fi); g_object_unref(st); g_object_unref(gf);
}

static void open_external_uri(const char *uri) {
    if (!uri || !*uri) return;
    char *argv[] = {"xdg-open", (char *)uri, NULL};
    g_spawn_async(NULL, argv, NULL, G_SPAWN_SEARCH_PATH | G_SPAWN_STDOUT_TO_DEV_NULL | G_SPAWN_STDERR_TO_DEV_NULL,
                  NULL, NULL, NULL, NULL);
}

static gboolean on_decide_policy(WebKitWebView *wv, WebKitPolicyDecision *dec, WebKitPolicyDecisionType dtype, gpointer ud) {
    (void)ud;
    if (dtype == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION || dtype == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
        WebKitNavigationAction *nav = webkit_navigation_policy_decision_get_navigation_action(WEBKIT_NAVIGATION_POLICY_DECISION(dec));
        const char *uri = webkit_uri_request_get_uri(webkit_navigation_action_get_request(nav));
        if (dtype == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION || !is_confined_shell_uri(uri)) {
            if (uri && (dtype == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION || webkit_navigation_action_is_user_gesture(nav)) &&
                (!g_ascii_strncasecmp(uri, "https://", 8) || !g_ascii_strncasecmp(uri, "http://", 7) ||
                 !g_ascii_strncasecmp(uri, "mailto:", 7)))
                open_external_uri(uri);
            return webkit_policy_decision_ignore(dec), TRUE;
        }
        const char *cur = webkit_web_view_get_uri(wv);
        if (cur && strncmp(cur, "http://127.0.0.1:", 17) == 0 && (strncmp(uri, "tauri://localhost/", 18) == 0 || strncmp(uri, "orb://localhost/", 16) == 0)) return webkit_web_view_load_uri(wv, uri), webkit_policy_decision_ignore(dec), TRUE;
    } else if (dtype == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) {
        WebKitResponsePolicyDecision *rdec = WEBKIT_RESPONSE_POLICY_DECISION(dec);
        if (!webkit_response_policy_decision_is_mime_type_supported(rdec))
            return webkit_policy_decision_download(dec), TRUE;
    }
    return FALSE;
}

static gboolean on_permission_request(WebKitWebView *wv, WebKitPermissionRequest *req, gpointer ud) {
    (void)wv; (void)ud;
    if (WEBKIT_IS_USER_MEDIA_PERMISSION_REQUEST(req) || WEBKIT_IS_DEVICE_INFO_PERMISSION_REQUEST(req)) {
        webkit_permission_request_allow(req);
        return TRUE;
    }
    return FALSE;
}

static void on_zenity_done(GObject *src, GAsyncResult *res, gpointer data) {
    WebKitFileChooserRequest *req = WEBKIT_FILE_CHOOSER_REQUEST(data);
    GSubprocess *proc = G_SUBPROCESS(src);
    gchar *out = NULL;
    if (g_subprocess_communicate_utf8_finish(proc, res, &out, NULL, NULL) &&
        g_subprocess_get_successful(proc) && out && *out) {
        gchar **lines = g_strsplit(out, "\n", -1);
        GPtrArray *files = g_ptr_array_new();
        for (gchar **p = lines; p && *p; ++p)
            if (**p) g_ptr_array_add(files, *p);
        g_ptr_array_add(files, NULL);
        if (files->len > 1) webkit_file_chooser_request_select_files(req, (const gchar *const *)files->pdata);
        else webkit_file_chooser_request_cancel(req);
        g_ptr_array_free(files, TRUE);
        g_strfreev(lines);
    } else {
        webkit_file_chooser_request_cancel(req);
    }
    g_free(out);
    g_object_unref(req);
}

static gboolean on_run_file_chooser(WebKitWebView *wv, WebKitFileChooserRequest *req, gpointer ud) {
    (void)wv; (void)ud;
    gboolean multi = webkit_file_chooser_request_get_select_multiple(req);
    const gchar *argv_multi[] = {"zenity", "--file-selection", "--multiple", "--separator=\n", NULL};
    const gchar *argv_single[] = {"zenity", "--file-selection", NULL};
    GSubprocess *proc = g_subprocess_newv(multi ? argv_multi : argv_single,
                                          G_SUBPROCESS_FLAGS_STDOUT_PIPE | G_SUBPROCESS_FLAGS_STDERR_SILENCE, NULL);
    if (!proc) return webkit_file_chooser_request_cancel(req), TRUE;
    g_object_ref(req);
    g_subprocess_communicate_utf8_async(proc, NULL, NULL, on_zenity_done, req);
    g_object_unref(proc);
    return TRUE;
}

static gboolean on_decide_destination(WebKitDownload *dl, const gchar *suggested, gpointer ud) {
    (void)ud;
    const char *xdg = g_get_user_special_dir(G_USER_DIRECTORY_DOWNLOAD);
    const char *home = getenv("HOME");
    if (!home || !*home) home = g_get_home_dir();
    gchar *dir = (xdg && *xdg && g_file_test(xdg, G_FILE_TEST_IS_DIR))
        ? g_strdup(xdg) : g_build_filename(home ? home : "/tmp", "Downloads", NULL);
    g_mkdir_with_parents(dir, 0755);
    gchar *base = g_path_get_basename((suggested && *suggested) ? suggested : "download");
    if (!*base || !strcmp(base, ".") || !strcmp(base, "..") || !strcmp(base, "/")) {
        g_free(base);
        base = g_strdup("download");
    }
    gchar *dest = g_build_filename(dir, base, NULL);
    if (g_file_test(dest, G_FILE_TEST_EXISTS)) {
        const char *dot = strrchr(base, '.');
        size_t stem_len = (dot && dot > base) ? (size_t)(dot - base) : strlen(base);
        const char *ext = (dot && dot > base) ? dot : "";
        gchar *stem = g_strndup(base, stem_len);
        for (int n = 1; n < 1000 && g_file_test(dest, G_FILE_TEST_EXISTS); ++n) {
            g_free(dest);
            gchar *cand = g_strdup_printf("%s (%d)%s", stem, n, ext);
            dest = g_build_filename(dir, cand, NULL);
            g_free(cand);
        }
        g_free(stem);
    }
    webkit_download_set_allow_overwrite(dl, FALSE);
    webkit_download_set_destination(dl, dest);
    g_free(dest);
    g_free(base);
    g_free(dir);
    return TRUE;
}

static void on_download_started(WebKitNetworkSession *session, WebKitDownload *dl, gpointer ud) {
    (void)session; (void)ud;
    g_signal_connect(dl, "decide-destination", G_CALLBACK(on_decide_destination), NULL);
}

/* The token reaches the page as a JS string literal: accept only [A-Za-z0-9_-], 32..256 chars. */
static int token_ok(const char *t) {
    size_t n = t ? strlen(t) : 0;
    if (n < 32 || n > 256) return 0;
    for (const char *p = t; *p; p++)
        if (!((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') || (*p >= '0' && *p <= '9') || *p == '_' || *p == '-')) return 0;
    return 1;
}

static char dist[PATH_MAX];

/* *ctx stays NULL outside shell mode; otherwise a context serving `dist` on orb:// and tauri://.
 * -1 when a UI root is configured but unusable: that must not fall back to an unconfined view. */
int orb_shell_context(WebKitWebContext **out) {
    const char *root = getenv("ORB_DIST_DIR");
    if (!root || !*root) root = getenv("ORB_UI_ROOT");
    *out = NULL;
    if (!root || !*root) return 0;
    if (!realpath(root, dist)) {
        g_warning("orb-webview-host: UI root %s is not usable", root);
        return -1;
    }
    read_dev_origin();
    /* Bound JSC/bmalloc/glibc heap retention in helper processes: disable FTL B3 compiler arenas
     * (Baseline+DFG is already sub-ms for SolidJS UI) and return freed glibc pages promptly. */
    setenv("JSC_useFTLJIT", "false", 0);
    setenv("JSC_collectContinuously", "0", 0);
    setenv("MALLOC_TRIM_THRESHOLD_", "65536", 0);
    /* WebKit keys its data directories (localStorage, IndexedDB) on the program name: share the
     * GTK shell's, so switching shells keeps the UI's stored state. */
    g_set_prgname("orb-desktop");
    WebKitMemoryPressureSettings *net_mp = webkit_memory_pressure_settings_new();
    webkit_memory_pressure_settings_set_memory_limit(net_mp, 48);
    webkit_memory_pressure_settings_set_conservative_threshold(net_mp, 0.25);
    webkit_memory_pressure_settings_set_strict_threshold(net_mp, 0.45);
    webkit_memory_pressure_settings_set_poll_interval(net_mp, 2.0);
    webkit_memory_pressure_settings_set_kill_threshold(net_mp, 0.0);
    webkit_network_session_set_memory_pressure_settings(net_mp);
    webkit_memory_pressure_settings_free(net_mp);
    /* Apply memory-pressure thresholds to WebKitWebContext as well (otherwise WPEWebProcess defaults
     * to full system RAM and never runs conservative/strict JSC + bmalloc scavenging). */
    WebKitMemoryPressureSettings *web_mp = webkit_memory_pressure_settings_new();
    webkit_memory_pressure_settings_set_memory_limit(web_mp, 144);
    webkit_memory_pressure_settings_set_conservative_threshold(web_mp, 0.20);
    webkit_memory_pressure_settings_set_strict_threshold(web_mp, 0.36);
    webkit_memory_pressure_settings_set_poll_interval(web_mp, 2.0);
    webkit_memory_pressure_settings_set_kill_threshold(web_mp, 0.0);
    WebKitWebContext *ctx = WEBKIT_WEB_CONTEXT(g_object_new(WEBKIT_TYPE_WEB_CONTEXT,
                                                            "memory-pressure-settings", web_mp, NULL));
    webkit_memory_pressure_settings_free(web_mp);
    webkit_web_context_set_cache_model(ctx, WEBKIT_CACHE_MODEL_DOCUMENT_VIEWER);
    WebKitSecurityManager *sm = webkit_web_context_get_security_manager(ctx);
    for (int i = 0; i < 2; ++i) {
        const char *sc = i ? "orb" : "tauri";
        webkit_web_context_register_uri_scheme(ctx, sc, on_uri_scheme, dist, NULL);
        webkit_security_manager_register_uri_scheme_as_secure(sm, sc);
        webkit_security_manager_register_uri_scheme_as_cors_enabled(sm, sc);
    }
    return *out = ctx, 0;
}

/* Injects the bridge and confines navigation. Returns 0, or -1 without a usable port and token. */
int orb_shell_configure(WebKitWebView *web, WebKitUserContentManager *ucm) {
    const char *port_s = getenv("ORB_LOCALD_PORT"), *token = getenv("ORB_LOCALD_TOKEN");
    char *end = NULL;
    long port = port_s ? strtol(port_s, &end, 10) : 0;
    if (!port_s || *end || port < 1024 || port > 65535 || !token_ok(token)) {
        g_warning("orb-webview-host: shell mode needs ORB_LOCALD_PORT and a valid ORB_LOCALD_TOKEN");
        return -1;
    }
    char *lit = g_strdup_printf("\"%s\"", token);
    char *js = g_strdup_printf(ORB_INIT_SCRIPT_TMPL, ORB_INIT_SCRIPT_NATIVE_CHROME, (unsigned)port, (unsigned)port, lit);
    /* Top frame only, and navigation keeps the top frame on the confined origins above. */
    static const gchar *const allow_list[] = { "http://127.0.0.1/*", "http://localhost/*", "orb://localhost/*", "tauri://localhost/*", NULL };
    WebKitUserScript *script = webkit_user_script_new(js, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
                                                      WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, allow_list, NULL);
    webkit_user_content_manager_add_script(ucm, script);
    webkit_user_script_unref(script);
    WebKitUserStyleSheet *idle_css = webkit_user_style_sheet_new(
        "html[data-window-focused=\"false\"] *,html[data-window-focused=\"false\"] *::before,html[data-window-focused=\"false\"] *::after{animation-play-state:paused !important;transition:none !important;caret-color:transparent !important;}",
        WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES, WEBKIT_USER_STYLE_LEVEL_USER, allow_list, NULL);
    webkit_user_content_manager_add_style_sheet(ucm, idle_css);
    webkit_user_style_sheet_unref(idle_css);
    g_free(js);
    g_free(lit);
    unsetenv("ORB_LOCALD_TOKEN"); /* the page has it now; WebKit's helper processes need not */
    g_signal_connect(web, "decide-policy", G_CALLBACK(on_decide_policy), NULL);
    g_signal_connect(web, "permission-request", G_CALLBACK(on_permission_request), NULL);
    g_signal_connect(web, "run-file-chooser", G_CALLBACK(on_run_file_chooser), NULL);
    static int dl_connected;
    if (!dl_connected) {
        WebKitNetworkSession *ns = webkit_network_session_get_default();
        if (ns) g_signal_connect(ns, "download-started", G_CALLBACK(on_download_started), NULL);
        dl_connected = 1;
    }
    WebKitSettings *wks = webkit_web_view_get_settings(web);
    g_object_set(wks, "enable-media-stream", TRUE, "enable-webaudio", TRUE,
                 "enable-webgl", FALSE, "enable-page-cache", FALSE, "enable-smooth-scrolling", FALSE,
                 "media-playback-requires-user-gesture", FALSE, "javascript-can-access-clipboard", TRUE, NULL);
    const char *dbg = getenv("ORB_DEBUG");
    if (dbg && *dbg && strcmp(dbg, "0") != 0)
        g_object_set(wks, "enable-developer-extras", TRUE, "enable-write-console-messages-to-stdout", TRUE, NULL);
    return 0;
}
