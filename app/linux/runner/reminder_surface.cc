#include "reminder_surface.h"

#include <algorithm>

#ifdef HAVE_GTK_LAYER_SHELL
#include <gtk-layer-shell.h>
#endif

namespace {

constexpr int kWidth = 440;
constexpr int kMargin = 16;

struct Surface {
  bool layer;
  gint64 height;
};

Surface* surface(GtkWindow* window) {
  return static_cast<Surface*>(
      g_object_get_data(G_OBJECT(window), "reminder-surface"));
}

GdkMonitor* fallback_monitor(GtkWindow* window) {
  auto* display = gtk_widget_get_display(GTK_WIDGET(window));
  auto* seat = gdk_display_get_default_seat(display);
  auto* pointer = seat == nullptr ? nullptr : gdk_seat_get_pointer(seat);
  if (pointer != nullptr) {
    gint x = 0;
    gint y = 0;
    gdk_device_get_position(pointer, nullptr, &x, &y);
    auto* monitor = gdk_display_get_monitor_at_point(display, x, y);
    if (monitor != nullptr) return monitor;
  }
  auto* primary = gdk_display_get_primary_monitor(display);
  return primary != nullptr ? primary : gdk_display_get_monitor(display, 0);
}

void resize_surface(GtkWindow* window) {
  auto* state = surface(window);
  auto* widget = GTK_WIDGET(window);
  GdkMonitor* monitor = nullptr;
  if (gtk_widget_get_mapped(widget)) {
    monitor = gdk_display_get_monitor_at_window(
        gtk_widget_get_display(widget), gtk_widget_get_window(widget));
  }
  if (monitor == nullptr) monitor = fallback_monitor(window);
  GdkRectangle area{0, 0, 1920, 1080};
  if (monitor != nullptr) gdk_monitor_get_workarea(monitor, &area);
  const auto height = static_cast<gint>(std::max<gint64>(1,
      std::min<gint64>(state->height, std::max(1, area.height - 2 * kMargin))));
  gtk_widget_set_size_request(widget, kWidth, height);
  gtk_window_resize(window, 1, 1);
  if (!state->layer) {
    gtk_window_move(window, area.x + std::max(0, area.width - kWidth - kMargin),
                    area.y + kMargin);
  }
}

void release_keyboard(GtkWindow* window) {
#ifdef HAVE_GTK_LAYER_SHELL
  if (surface(window)->layer) {
    gtk_layer_set_keyboard_mode(window, GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND);
    gtk_layer_try_force_commit(window);
  }
#endif
}

gboolean focus_out(GtkWidget* window, GdkEventFocus*, gpointer) {
  release_keyboard(GTK_WINDOW(window));
  return FALSE;
}

gboolean mapped(GtkWidget* window, GdkEvent*, gpointer) {
  resize_surface(GTK_WINDOW(window));
  gtk_widget_queue_draw(window);
  return FALSE;
}

}

void reminder_surface_initialize(GtkWindow* window) {
  auto* state = g_new0(Surface, 1);
  state->height = 1;
  g_object_set_data_full(G_OBJECT(window), "reminder-surface", state, g_free);
  gtk_window_set_decorated(window, FALSE);
  gtk_window_set_resizable(window, FALSE);
  gtk_window_set_focus_on_map(window, FALSE);
  gtk_window_set_skip_taskbar_hint(window, TRUE);
  gtk_window_set_skip_pager_hint(window, TRUE);
#ifdef HAVE_GTK_LAYER_SHELL
  state->layer = gtk_layer_is_supported();
  if (state->layer) {
    gtk_layer_init_for_window(window);
    gtk_layer_set_namespace(window, "easycalendar-reminders");
    gtk_layer_set_layer(window, GTK_LAYER_SHELL_LAYER_OVERLAY);
    gtk_layer_set_anchor(window, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
    gtk_layer_set_anchor(window, GTK_LAYER_SHELL_EDGE_RIGHT, TRUE);
    gtk_layer_set_margin(window, GTK_LAYER_SHELL_EDGE_TOP, kMargin);
    gtk_layer_set_margin(window, GTK_LAYER_SHELL_EDGE_RIGHT, kMargin);
    gtk_layer_set_exclusive_zone(window, 0);
    gtk_layer_set_keyboard_mode(window, GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND);
    // The compositor chooses the focused output when the surface is mapped.
    gtk_layer_set_monitor(window, nullptr);
  }
#endif
  if (!state->layer) gtk_window_set_keep_above(window, TRUE);
  gtk_widget_set_size_request(GTK_WIDGET(window), kWidth, 1);
  g_signal_connect(window, "focus-out-event", G_CALLBACK(focus_out), nullptr);
  g_signal_connect(window, "map-event", G_CALLBACK(mapped), nullptr);
}

void reminder_surface_update(GtkWindow* window, bool visible, gint64 height) {
  if (!visible) {
    release_keyboard(window);
    gtk_widget_hide(GTK_WIDGET(window));
    return;
  }
  surface(window)->height = height;
  resize_surface(window);
  gtk_widget_show(GTK_WIDGET(window));
  gtk_widget_queue_draw(GTK_WIDGET(window));
  auto* child = gtk_bin_get_child(GTK_BIN(window));
  if (child != nullptr) gtk_widget_queue_draw(child);
}

void reminder_surface_focus(GtkWindow* window) {
  if (!gtk_widget_get_visible(GTK_WIDGET(window))) return;
#ifdef HAVE_GTK_LAYER_SHELL
  if (surface(window)->layer) {
    gtk_layer_set_keyboard_mode(window, GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE);
    gtk_layer_try_force_commit(window);
  } else
#endif
  {
    gtk_window_present(window);
  }
  auto* child = gtk_bin_get_child(GTK_BIN(window));
  if (child != nullptr) gtk_widget_grab_focus(child);
}
