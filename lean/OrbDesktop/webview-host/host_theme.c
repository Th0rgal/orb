/* System dark-mode bridge for WPEDisplayHeadless (docs/ui/leanui-wpe.md).
 * Headless WPE has no desktop settings backend, so WPE_SETTING_DARK_MODE defaults to FALSE and
 * prefers-color-scheme stays "light". Query org.freedesktop.portal.Settings
 * (org.freedesktop.appearance / color-scheme) on the session D-Bus, subscribe to SettingChanged
 * for live theme switches, and fall back to GTK_THEME / gtk settings.ini when unavailable. */
#define _GNU_SOURCE
#include "host.h"
#include <gio/gio.h>
#include <stdlib.h>
#include <string.h>

static void apply_dark(WPESettings *settings, gboolean dark) {
    wpe_settings_set_boolean(settings, WPE_SETTING_DARK_MODE, dark, WPE_SETTINGS_SOURCE_PLATFORM, NULL);
}

static gboolean unwrap_u32(GVariant *v, guint32 *out) {
    GVariant *cur = g_variant_ref(v);
    for (int depth = 0; depth < 4 && g_variant_is_of_type(cur, G_VARIANT_TYPE_VARIANT); depth++) {
        GVariant *inner = g_variant_get_variant(cur);
        g_variant_unref(cur);
        cur = inner;
    }
    gboolean ok = g_variant_is_of_type(cur, G_VARIANT_TYPE_UINT32);
    if (ok) *out = g_variant_get_uint32(cur);
    g_variant_unref(cur);
    return ok;
}

static gboolean name_is_dark(const char *s) {
    if (!s || !*s) return FALSE;
    gchar *lc = g_ascii_strdown(s, -1);
    gboolean dark = strstr(lc, ":dark") != NULL || g_str_has_suffix(lc, "-dark");
    g_free(lc);
    return dark;
}

static gboolean ini_prefers_dark(const char *path) {
    GKeyFile *kf = g_key_file_new();
    gboolean dark = FALSE;
    if (g_key_file_load_from_file(kf, path, G_KEY_FILE_NONE, NULL)) {
        GError *err = NULL;
        gboolean pref = g_key_file_get_boolean(kf, "Settings", "gtk-application-prefer-dark-theme", &err);
        if (!err) dark = pref;
        else {
            g_clear_error(&err);
            gchar *theme = g_key_file_get_string(kf, "Settings", "gtk-theme-name", NULL);
            dark = name_is_dark(theme);
            g_free(theme);
        }
    }
    g_key_file_free(kf);
    return dark;
}

static gboolean fallback_dark(void) {
    const char *gtk_theme = getenv("GTK_THEME");
    if (gtk_theme && *gtk_theme) return name_is_dark(gtk_theme);
    const char *cfg = g_get_user_config_dir();
    if (!cfg || !*cfg) return FALSE;
    static const char *const files[] = {"gtk-4.0/settings.ini", "gtk-3.0/settings.ini"};
    for (size_t i = 0; i < G_N_ELEMENTS(files); i++) {
        gchar *p = g_build_filename(cfg, files[i], NULL);
        gboolean dark = ini_prefers_dark(p);
        g_free(p);
        if (dark) return TRUE;
    }
    return FALSE;
}

static void on_setting_changed(GDBusConnection *conn, const gchar *sender, const gchar *path,
                               const gchar *iface, const gchar *sig, GVariant *params, gpointer ud) {
    (void)conn; (void)sender; (void)path; (void)iface; (void)sig;
    const gchar *ns = NULL, *key = NULL;
    GVariant *val = NULL;
    g_variant_get(params, "(&s&sv)", &ns, &key, &val);
    guint32 scheme = 0;
    if (!strcmp(ns, "org.freedesktop.appearance") && !strcmp(key, "color-scheme") && unwrap_u32(val, &scheme)) {
        WPESettings *settings = WPE_SETTINGS(ud);
        apply_dark(settings, scheme == 1 ? TRUE : (scheme == 2 ? FALSE : fallback_dark()));
    }
    g_variant_unref(val);
}

static void on_portal_read_done(GObject *src, GAsyncResult *ar, gpointer ud) {
    WPESettings *settings = WPE_SETTINGS(ud);
    GVariant *res = g_dbus_connection_call_finish(G_DBUS_CONNECTION(src), ar, NULL);
    if (res) {
        GVariant *outer = NULL;
        g_variant_get(res, "(v)", &outer);
        guint32 scheme = 0;
        if (outer && unwrap_u32(outer, &scheme) && (scheme == 1 || scheme == 2))
            apply_dark(settings, scheme == 1);
        if (outer) g_variant_unref(outer);
        g_variant_unref(res);
    }
    g_object_unref(settings);
}

static void on_bus_ready(GObject *src, GAsyncResult *ar, gpointer ud) {
    (void)src;
    WPESettings *settings = WPE_SETTINGS(ud);
    GDBusConnection *bus = g_bus_get_finish(ar, NULL);
    if (!bus) { g_object_unref(settings); return; }
    g_dbus_connection_signal_subscribe(
        bus, "org.freedesktop.portal.Desktop", "org.freedesktop.portal.Settings", "SettingChanged",
        "/org/freedesktop/portal/desktop", "org.freedesktop.appearance",
        G_DBUS_SIGNAL_FLAGS_NONE, on_setting_changed, g_object_ref(settings), g_object_unref);
    g_dbus_connection_call(
        bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.Settings", "Read",
        g_variant_new("(ss)", "org.freedesktop.appearance", "color-scheme"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 250, NULL, on_portal_read_done, settings);
    g_object_unref(bus);
}

void orb_theme_init(WPEDisplay *display) {
    WPESettings *settings = wpe_display_get_settings(display);
    if (!settings) return;
    const char *override = getenv("ORB_COLOR_SCHEME");
    if (override && !g_ascii_strcasecmp(override, "dark")) { apply_dark(settings, TRUE); return; }
    if (override && !g_ascii_strcasecmp(override, "light")) { apply_dark(settings, FALSE); return; }

    /* Apply local GTK/env fallback immediately (0 ms) and query XDG portal asynchronously. */
    apply_dark(settings, fallback_dark());
    g_bus_get(G_BUS_TYPE_SESSION, NULL, on_bus_ready, g_object_ref(settings));
}
