#pragma once
#include <gtk/gtk.h>
#include <stdint.h>

struct wl_display;
struct wl_registry;
struct wl_compositor;
struct wl_subcompositor;
struct wl_surface;
struct wl_subsurface;
struct wl_callback;

typedef struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_subcompositor *subcompositor;
    struct wl_surface *surface;
    struct wl_subsurface *subsurface;
    struct wl_surface *parent;
    struct wl_callback *frame_cb;
    int x, y, scale;
    gboolean positioned;
    gboolean above; /* stack above the window (an overlay) instead of below it (a pane) */
    gboolean frame_pending; /* TRUE between Vulkan present and Wayland compositor frame-done */
} OrbWlSubsurface;

/* Ensure a Wayland subsurface below (or, with `above`, over) the GTK window for Vulkan WSI presentation.
 * Sets *moved to TRUE when position/creation requires a parent surface commit. */
gboolean orb_wl_subsurface_ensure(OrbWlSubsurface *sub, GtkWidget *canvas, gboolean *moved);

/* Arm/cancel a wl_surface.frame callback so off-workspace/occluded animations pause automatically. */
void orb_wl_subsurface_arm_frame(OrbWlSubsurface *sub);
void orb_wl_subsurface_cancel_frame(OrbWlSubsurface *sub);

/* Destroy the Wayland subsurface (call only after Vulkan has destroyed its swapchain/surface). */
void orb_wl_subsurface_detach(OrbWlSubsurface *sub);

/* Punch a transparent hole for the Vulkan subsurface while squaring off inner right corners. */
void orb_wl_subsurface_draw_mask(cairo_t *cr, int width, int height, gboolean light);
