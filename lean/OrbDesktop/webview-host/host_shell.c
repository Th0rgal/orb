/* Shell mode of orb-webview-host (`--leanui-wpe`, docs/ui/leanui-wpe.md P3): the same web setup as
 * the GTK shell (linux_shell/main.c), on WPE. Enabled by ORB_UI_ROOT (or ORB_DIST_DIR):
 * - orb://localhost and tauri://localhost serve that directory, confined (realpath prefix check);
 * - the Tauri-compatible bridge (orb_init_script.h) is injected at document start, wired to the
 *   orb-locald at ORB_LOCALD_PORT with ORB_LOCALD_TOKEN (set by the LeanUI process);
 * - navigation stays on the shell's own origins and new windows are refused.
 * The URI helpers below are linux_shell/main.c's, until P4 retires the GTK shell. */
#define _GNU_SOURCE
#include "host.h"
#include "orb_init_script.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

/* The token reaches the page as a JS string literal: accept only [A-Za-z0-9_-], 32..256 chars. */
static int token_ok(const char *t) {
    size_t n = t ? strlen(t) : 0;
    if (n < 32 || n > 256) return 0;
    for (const char *p = t; *p; p++)
        if (!((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') || (*p >= '0' && *p <= '9') || *p == '_' || *p == '-')) return 0;
    return 1;
}

static char dist[PATH_MAX];

/* NULL outside shell mode. Otherwise a context serving `dist` on orb:// and tauri://. */
WebKitWebContext *orb_shell_context(void) {
    const char *root = getenv("ORB_DIST_DIR");
    if (!root || !*root) root = getenv("ORB_UI_ROOT");
    if (!root || !*root || !realpath(root, dist)) return NULL;
    WebKitWebContext *ctx = webkit_web_context_new();
    WebKitSecurityManager *sm = webkit_web_context_get_security_manager(ctx);
    for (int i = 0; i < 2; ++i) {
        const char *sc = i ? "orb" : "tauri";
        webkit_web_context_register_uri_scheme(ctx, sc, on_uri_scheme, dist, NULL);
        webkit_security_manager_register_uri_scheme_as_secure(sm, sc);
        webkit_security_manager_register_uri_scheme_as_cors_enabled(sm, sc);
    }
    return ctx;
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
    static const gchar *const allow_list[] = { "http://127.0.0.1/*", "http://localhost/*", "orb://localhost/*", "tauri://localhost/*", "file:///*", NULL };
    WebKitUserScript *script = webkit_user_script_new(js, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
                                                      WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, allow_list, NULL);
    webkit_user_content_manager_add_script(ucm, script);
    webkit_user_script_unref(script);
    g_free(js);
    g_free(lit);
    g_signal_connect(web, "decide-policy", G_CALLBACK(on_decide_policy), NULL);
    WebKitSettings *wks = webkit_web_view_get_settings(web);
    g_object_set(wks, "enable-media-stream", TRUE, "enable-webaudio", TRUE, "media-playback-requires-user-gesture", FALSE, NULL);
    return 0;
}
