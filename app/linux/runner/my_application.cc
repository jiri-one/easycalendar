#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <glib/gstdio.h>
#include <langinfo.h>
#include <locale.h>
#include <cstdint>
#include <cstring>
#include <initializer_list>
#include <utility>

#include "flutter/generated_plugin_registrant.h"
#include "reminder_surface.h"

#define REMINDER_APPLICATION_ID APPLICATION_ID ".Reminders"

enum ReminderCommand {
  kSync = 1,
  kFocus = 2,
  kQuit = 4,
  kRestartWhenIdle = 8,
};

struct _MyApplication {
  GtkApplication parent_instance;
  guint control_id;
  bool pending_sync;
  bool reminders;
  bool reminder_ready;
  bool restart;
  bool quitting;
  guint reminder_commands;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void flush_reminder_commands(MyApplication* self) {
  if (!self->reminder_ready || self->quitting) return;
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(self));
  if (windows == nullptr) return;
  auto* channel = FL_METHOD_CHANNEL(
      g_object_get_data(G_OBJECT(windows->data), "reminder-channel"));
  if (channel == nullptr) return;
  const guint pending = self->reminder_commands;
  self->reminder_commands = 0;
  if (pending & kQuit) {
    fl_method_channel_invoke_method(channel, "quit", nullptr, nullptr, nullptr,
                                    nullptr);
    return;
  }
  for (const auto& command : {
           std::pair<guint, const gchar*>{kSync, "sync"}, {kFocus, "focus"},
           {kRestartWhenIdle, "restartWhenIdle"}}) {
    if (pending & command.first) {
      fl_method_channel_invoke_method(channel, command.second, nullptr, nullptr,
                                      nullptr, nullptr);
    }
  }
}

static void reminder_control_method(GDBusConnection*, const gchar*,
                                    const gchar*, const gchar*,
                                    const gchar* method, GVariant*,
                                    GDBusMethodInvocation* invocation,
                                    gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  if (g_str_equal(method, "Sync")) {
    self->reminder_commands |= kSync;
  } else if (g_str_equal(method, "Focus")) {
    self->reminder_commands |= kFocus;
  } else if (g_str_equal(method, "Quit")) {
    self->reminder_commands |= kQuit;
  } else if (g_str_equal(method, "RestartWhenIdle")) {
    self->reminder_commands |= kRestartWhenIdle;
  } else {
    g_dbus_method_invocation_return_error_literal(invocation, G_DBUS_ERROR,
        G_DBUS_ERROR_UNKNOWN_METHOD, "Unknown reminder command.");
    return;
  }
  flush_reminder_commands(self);
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

static FlMethodChannel* control_channel(MyApplication* self) {
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(self));
  if (windows == nullptr) return nullptr;
  auto* window = G_OBJECT(windows->data);
  if (g_object_get_data(window, "calendar-control-ready") == nullptr) return nullptr;
  return FL_METHOD_CHANNEL(g_object_get_data(window, "desktop-channel"));
}

static void flush_calendar_sync(MyApplication* self) {
  if (!self->pending_sync) return;
  auto* channel = control_channel(self);
  if (channel == nullptr) return;
  self->pending_sync = false;
  fl_method_channel_invoke_method(channel, "syncCalendar", nullptr, nullptr,
                                  nullptr, nullptr);
}

static void visibility_finished(GObject* object, GAsyncResult* result,
                                gpointer user_data) {
  auto* invocation = G_DBUS_METHOD_INVOCATION(user_data);
  g_autoptr(FlMethodResponse) response = fl_method_channel_invoke_method_finish(
      FL_METHOD_CHANNEL(object), result, nullptr);
  if (response != nullptr && FL_IS_METHOD_SUCCESS_RESPONSE(response)) {
    FlValue* value = fl_method_success_response_get_result(
        FL_METHOD_SUCCESS_RESPONSE(response));
    if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL) {
      g_dbus_method_invocation_return_value(invocation,
          g_variant_new("(b)", fl_value_get_bool(value)));
      return;
    }
  }
  g_dbus_method_invocation_return_error_literal(invocation, G_DBUS_ERROR,
      G_DBUS_ERROR_FAILED, "Could not change calendar visibility.");
}

static void calendar_control_method(GDBusConnection*, const gchar*,
                                    const gchar*, const gchar*,
                                    const gchar* method, GVariant* args,
                                    GDBusMethodInvocation* invocation,
                                    gpointer user_data) {
  auto* self = MY_APPLICATION(user_data);
  if (g_str_equal(method, "Sync")) {
    self->pending_sync = true;
    flush_calendar_sync(self);
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }
  auto* channel = control_channel(self);
  if (channel == nullptr) {
    g_dbus_method_invocation_return_error_literal(invocation, G_DBUS_ERROR,
        G_DBUS_ERROR_FAILED, "EasyCalendar is still starting.");
    return;
  }
  const gchar* key;
  const gchar* href;
  gboolean expected;
  gboolean visible;
  g_variant_get(args, "(&s&sbb)", &key, &href, &expected, &visible);
  g_autoptr(FlValue) values = fl_value_new_list();
  fl_value_append_take(values, fl_value_new_string(key));
  fl_value_append_take(values, fl_value_new_string(href));
  fl_value_append_take(values, fl_value_new_bool(expected));
  fl_value_append_take(values, fl_value_new_bool(visible));
  fl_method_channel_invoke_method(channel, "compareCalendarVisibility", values,
                                  nullptr, visibility_finished, invocation);
}

static gboolean my_application_dbus_register(GApplication* app,
    GDBusConnection* connection, const gchar* object_path, GError** error) {
  if (!G_APPLICATION_CLASS(my_application_parent_class)->dbus_register(
          app, connection, object_path, error)) return FALSE;
  auto* self = MY_APPLICATION(app);
  const gchar* xml = self->reminders
      ? "<node><interface name='" REMINDER_APPLICATION_ID ".Control'>"
        "<method name='Sync'/><method name='Focus'/><method name='Quit'/>"
        "<method name='RestartWhenIdle'/></interface></node>"
      : "<node><interface name='" APPLICATION_ID ".Control'>"
      "<method name='Sync'/>"
      "<method name='CompareVisibility'><arg type='s' direction='in'/>"
      "<arg type='s' direction='in'/><arg type='b' direction='in'/>"
      "<arg type='b' direction='in'/><arg type='b' direction='out'/>"
      "</method></interface></node>";
  g_autoptr(GDBusNodeInfo) node = g_dbus_node_info_new_for_xml(xml, error);
  if (node == nullptr) return FALSE;
  static const GDBusInterfaceVTable control = {
      calendar_control_method, nullptr, nullptr, {nullptr}};
  static const GDBusInterfaceVTable reminders = {
      reminder_control_method, nullptr, nullptr, {nullptr}};
  self->control_id = g_dbus_connection_register_object(connection,
      self->reminders ? "/one/jiri/easycalendar/Reminders/Control"
                      : "/one/jiri/easycalendar/Control",
      node->interfaces[0], self->reminders ? &reminders : &control,
      app, nullptr, error);
  return self->control_id != 0;
}

static void my_application_dbus_unregister(GApplication* app,
    GDBusConnection* connection, const gchar* object_path) {
  auto* self = MY_APPLICATION(app);
  if (self->control_id != 0) {
    g_dbus_connection_unregister_object(connection, self->control_id);
    self->control_id = 0;
  }
  G_APPLICATION_CLASS(my_application_parent_class)->dbus_unregister(
      app, connection, object_path);
}

static const gchar* user_locale(const gchar* category) {
  for (const auto* name : {"LC_ALL", category, "LANG"}) {
    const auto* value = g_getenv(name);
    if (value != nullptr && *value != '\0') return value;
  }
  return "C";
}

static FlValue* desktop_appearance(GtkWidget* window) {
  FlValue* result = fl_value_new_map();
  g_autofree gchar* name = nullptr;
  GtkSettings* settings = gtk_widget_get_settings(window);
  g_object_get(settings, "gtk-font-name", &name, nullptr);
  if (name != nullptr) {
    g_autoptr(PangoFontDescription) font =
        pango_font_description_from_string(name);
    const gchar* family = pango_font_description_get_family(font);
    double points = pango_font_description_get_size(font) /
                    static_cast<double>(PANGO_SCALE);
    if (pango_font_description_get_size_is_absolute(font)) points *= 72.0 / 96.0;
    if (family != nullptr && points > 0) {
      fl_value_set_string_take(result, "family", fl_value_new_string(family));
      fl_value_set_string_take(result, "points", fl_value_new_float(points));
    }
  }
  auto* schema_source = g_settings_schema_source_get_default();
  g_autoptr(GSettingsSchema) schema =
      schema_source == nullptr ? nullptr : g_settings_schema_source_lookup(
          schema_source, "org.gnome.desktop.interface", TRUE);
  if (schema != nullptr && g_settings_schema_has_key(schema, "text-scaling-factor")) {
    g_autoptr(GSettings) interface_settings =
        g_settings_new_full(schema, nullptr, nullptr);
    fl_value_set_string_take(result, "scale", fl_value_new_float(
        g_settings_get_double(interface_settings, "text-scaling-factor")));
  }

  const gchar* time_locale = user_locale("LC_TIME");
  fl_value_set_string_take(result, "messages",
                           fl_value_new_string(user_locale("LC_MESSAGES")));
  locale_t calendar = newlocale(LC_TIME_MASK, time_locale, nullptr);
  if (calendar != nullptr) {
    fl_value_set_string_take(result, "timeLocale", fl_value_new_string(time_locale));
    // glibc returns the encoded date as a word in the pointer slot.
    auto origin = reinterpret_cast<uintptr_t>(
        nl_langinfo_l(_NL_TIME_WEEK_1STDAY, calendar));
    fl_value_set_string_take(result, "weekOrigin", fl_value_new_int(origin));
    fl_value_set_string_take(result, "firstWeekday",
        fl_value_new_int(*nl_langinfo_l(_NL_TIME_FIRST_WEEKDAY, calendar)));
    fl_value_set_string_take(result, "minimumDays",
        fl_value_new_int(*nl_langinfo_l(_NL_TIME_WEEK_1STWEEK, calendar)));
    freelocale(calendar);
  }

  gint count = 0;
  PangoFontFamily** families = nullptr;
  pango_font_map_list_families(
      pango_context_get_font_map(gtk_widget_get_pango_context(window)),
      &families, &count);
  FlValue* names = fl_value_new_list();
  for (gint i = 0; i < count; ++i) {
    fl_value_append_take(names,
                        fl_value_new_string(pango_font_family_get_name(families[i])));
  }
  g_free(families);
  fl_value_set_string_take(result, "families", names);
  return result;
}

static void calendar_file_chosen(GtkNativeDialog* dialog, gint response,
                                 gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autofree gchar* filename = response == GTK_RESPONSE_ACCEPT
      ? gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(dialog))
      : nullptr;
  g_autofree gchar* path = filename == nullptr
      ? nullptr
      : g_filename_to_utf8(filename, -1, nullptr, nullptr, nullptr);
  g_autoptr(FlValue) value =
      path == nullptr ? fl_value_new_null() : fl_value_new_string(path);
  fl_method_call_respond_success(call, value, nullptr);
  g_object_unref(dialog);
}

static void choose_calendar_file(GtkWindow* window, FlMethodCall* call, bool save) {
  auto* dialog = gtk_file_chooser_native_new(
      nullptr, window, save ? GTK_FILE_CHOOSER_ACTION_SAVE
                           : GTK_FILE_CHOOSER_ACTION_OPEN, nullptr, nullptr);
  auto* chooser = GTK_FILE_CHOOSER(dialog);
  gtk_file_chooser_set_local_only(chooser, TRUE);
  auto* filter = gtk_file_filter_new();
  gtk_file_filter_add_pattern(filter, "*.[iI][cC][sS]");
  gtk_file_filter_set_name(filter, "*.ics");
  gtk_file_chooser_add_filter(chooser, filter);
  if (save) {
    gtk_file_chooser_set_do_overwrite_confirmation(chooser, TRUE);
    FlValue* args = fl_method_call_get_args(call);
    if (fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      gtk_file_chooser_set_current_name(chooser, fl_value_get_string(args));
    }
  }
  gtk_native_dialog_set_modal(GTK_NATIVE_DIALOG(dialog), TRUE);
  g_signal_connect(dialog, "response", G_CALLBACK(calendar_file_chosen),
                   g_object_ref(call));
  gtk_native_dialog_show(GTK_NATIVE_DIALOG(dialog));
}

static void drag_received(GtkWidget*, GdkDragContext* drag, gint, gint,
                          GtkSelectionData* selection, guint, guint time,
                          gpointer data) {
  g_auto(GStrv) uris = gtk_selection_data_get_uris(selection);
  g_autofree gchar* host = nullptr;
  g_autofree gchar* filename =
      uris == nullptr || uris[0] == nullptr || uris[1] != nullptr
          ? nullptr : g_filename_from_uri(uris[0], &host, nullptr);
  g_autofree gchar* path = filename == nullptr
      ? nullptr
      : g_filename_to_utf8(filename, -1, nullptr, nullptr, nullptr);
  const auto size = path == nullptr ? 0 : strlen(path);
  bool calendar = size > 4 &&
                  (host == nullptr || g_ascii_strcasecmp(host, "localhost") == 0) &&
                  g_ascii_strcasecmp(path + size - 4, ".ics") == 0;
  if (calendar) {
    g_autoptr(FlValue) value = fl_value_new_string(path);
    fl_method_channel_invoke_method(FL_METHOD_CHANNEL(data), "dropCalendarFile",
                                    value, nullptr, nullptr, nullptr);
  }
  gtk_drag_finish(drag, calendar, FALSE, time);
}

static void desktop_method_call(FlMethodChannel*, FlMethodCall* call,
                                gpointer window) {
  const gchar* method = fl_method_call_get_name(call);
  if (g_str_equal(method, "calendarControlReady")) {
    g_object_set_data(G_OBJECT(window), "calendar-control-ready", GINT_TO_POINTER(1));
    auto* app = gtk_window_get_application(GTK_WINDOW(window));
    flush_calendar_sync(MY_APPLICATION(app));
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (g_str_equal(method, "getAppearance")) {
    g_autoptr(FlValue) value = desktop_appearance(GTK_WIDGET(window));
    fl_method_call_respond_success(call, value, nullptr);
  } else if (g_str_equal(method, "openCalendarFile") ||
             g_str_equal(method, "saveCalendarFile")) {
    choose_calendar_file(GTK_WINDOW(window), call,
                         g_str_equal(method, "saveCalendarFile"));
  } else if (g_str_equal(method, "takeCalendarFiles")) {
    auto* paths = static_cast<GPtrArray*>(
        g_object_get_data(G_OBJECT(window), "pending-calendar-files"));
    g_autoptr(FlValue) files = fl_value_new_list();
    for (guint i = 0; i < paths->len; ++i) {
      fl_value_append_take(files, fl_value_new_string(
          static_cast<const gchar*>(g_ptr_array_index(paths, i))));
    }
    g_ptr_array_set_size(paths, 0);
    fl_method_call_respond_success(call, files, nullptr);
  } else if (g_str_equal(method, "getTimeZone")) {
    g_autoptr(GTimeZone) zone = g_time_zone_new_local();
    g_autoptr(FlValue) value =
        fl_value_new_string(g_time_zone_get_identifier(zone));
    fl_method_call_respond_success(call, value, nullptr);
  } else if (g_str_equal(method, "getCacheDirectory")) {
    g_autofree gchar* directory =
        g_build_filename(g_get_user_data_dir(), APPLICATION_ID, nullptr);
    if (g_mkdir_with_parents(directory, 0700) != 0 ||
        g_chmod(directory, 0700) != 0) {
      fl_method_call_respond_error(call, "storage", nullptr, nullptr, nullptr);
      return;
    }
    g_autoptr(FlValue) value = fl_value_new_string(directory);
    fl_method_call_respond_success(call, value, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

static void first_frame_cb(FlView* view, GtkWindow* window) {
  gtk_widget_show(GTK_WIDGET(window));
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static gboolean quit_reminders(gpointer data) {
  g_application_quit(G_APPLICATION(data));
  return G_SOURCE_REMOVE;
}

static void reminder_method_call(FlMethodChannel*, FlMethodCall* call,
                                 gpointer data) {
  auto* window = GTK_WINDOW(data);
  auto* self = MY_APPLICATION(gtk_window_get_application(window));
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlValue) result = nullptr;
  if (g_str_equal(method, "ready")) {
    self->reminder_ready = true;
    flush_reminder_commands(self);
    result = fl_value_new_int(reminder_surface_limit(window));
  } else if (g_str_equal(method, "setSurface")) {
    FlValue* visible = fl_value_get_type(args) == FL_VALUE_TYPE_MAP
        ? fl_value_lookup_string(args, "visible") : nullptr;
    FlValue* height = fl_value_get_type(args) == FL_VALUE_TYPE_MAP
        ? fl_value_lookup_string(args, "height") : nullptr;
    if (visible == nullptr || height == nullptr ||
        fl_value_get_type(visible) != FL_VALUE_TYPE_BOOL ||
        fl_value_get_type(height) != FL_VALUE_TYPE_INT) {
      fl_method_call_respond_error(call, "arguments", "Expected visible and height.",
                                   nullptr, nullptr);
      return;
    }
    reminder_surface_update(window, fl_value_get_bool(visible),
                             fl_value_get_int(height));
  } else if (g_str_equal(method, "focusSurface")) {
    reminder_surface_focus(window);
  } else if (g_str_equal(method, "quit")) {
    if (fl_value_get_type(args) != FL_VALUE_TYPE_BOOL) {
      fl_method_call_respond_error(call, "arguments", "Expected restart boolean.",
                                   nullptr, nullptr);
      return;
    }
    if (!self->quitting) {
      self->quitting = true;
      self->restart = fl_value_get_bool(args);
      reminder_surface_update(window, false, 1);
      g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, quit_reminders, g_object_ref(self),
                       g_object_unref);
    }
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, result, nullptr);
}

static gboolean reminder_delete(GtkWidget*, GdkEvent*, gpointer) {
  return TRUE;
}

static gboolean reminder_focus_event(GtkWidget* widget, GdkEventFocus* event,
                                     gpointer) {
  auto* channel = FL_METHOD_CHANNEL(
      g_object_get_data(G_OBJECT(widget), "reminder-channel"));
  if (channel != nullptr) {
    g_autoptr(FlValue) focused = fl_value_new_bool(event->in);
    fl_method_channel_invoke_method(channel, "viewFocus", focused, nullptr,
                                    nullptr, nullptr);
  }
  return FALSE;
}

static void reminder_limit_changed(GtkWindow* window, gint limit) {
  auto* channel = FL_METHOD_CHANNEL(
      g_object_get_data(G_OBJECT(window), "reminder-channel"));
  g_autoptr(FlValue) value = fl_value_new_int(limit);
  fl_method_channel_invoke_method(channel, "surfaceLimit", value, nullptr,
                                  nullptr, nullptr);
}

// window_manager drops Flutter's own handler, and GTK would then destroy the
// view while the engine still draws into it.
static gboolean window_closed(GtkWidget* window, GdkEvent*,
                              gpointer application) {
  // Quitting may wait for the clipboard manager.
  gtk_widget_hide(window);
  g_application_quit(G_APPLICATION(application));
  return TRUE;
}

static void my_application_activate(GApplication* application) {
  auto* self = MY_APPLICATION(application);
  auto* gtk_application = GTK_APPLICATION(application);
  if (GList* windows = gtk_application_get_windows(gtk_application)) {
    if (self->reminders) {
      self->reminder_commands |= kFocus;
      flush_reminder_commands(self);
      return;
    }
    auto* existing = GTK_WINDOW(windows->data);
    if (gtk_widget_get_visible(GTK_WIDGET(existing))) {
      gtk_window_present(existing);
    }
    return;
  }

  auto* window = GTK_WINDOW(gtk_application_window_new(gtk_application));
  gtk_window_set_title(window, "EasyCalendar");
  gtk_window_set_icon_name(window, APPLICATION_ID);
  if (self->reminders) {
    reminder_surface_initialize(window, reminder_limit_changed);
    g_signal_connect(window, "delete-event", G_CALLBACK(reminder_delete), nullptr);
  } else {
    g_object_set_data_full(G_OBJECT(window), "pending-calendar-files",
                           g_ptr_array_new_with_free_func(g_free),
                           reinterpret_cast<GDestroyNotify>(g_ptr_array_unref));
    gtk_window_set_default_size(window, 1280, 860);
    gtk_widget_set_size_request(GTK_WIDGET(window), 640, 480);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  gchar* reminder_args[] = {const_cast<gchar*>("--reminders"), nullptr};
  if (self->reminders) {
    fl_dart_project_set_dart_entrypoint_arguments(project, reminder_args);
  }
  // The software renderer draws text only through Skia.
  if (g_strcmp0(g_getenv("FLUTTER_LINUX_RENDERER"), "software") == 0) {
    fl_dart_project_set_enable_impeller(project, FALSE);
  }
  FlView* view = fl_view_new(project);
  const GdkRGBA background{1, 1, 1, 1};
  fl_view_set_background_color(view, &background);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  if (!self->reminders) {
    g_signal_connect(view, "first-frame", G_CALLBACK(first_frame_cb), window);
  }
  gtk_widget_realize(GTK_WIDGET(view));
  if (!self->reminders) {
    fl_register_plugins(FL_PLUGIN_REGISTRY(view));
    // The plugin's own handler may still refuse to close.
    g_signal_connect_after(window, "delete-event", G_CALLBACK(window_closed),
                           application);
  }

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "easycalendar/desktop", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, desktop_method_call, window,
                                            nullptr);
  g_object_set_data_full(G_OBJECT(window), "desktop-channel", g_object_ref(channel),
                         g_object_unref);
  if (self->reminders) {
    g_autoptr(FlMethodChannel) reminders = fl_method_channel_new(
        fl_engine_get_binary_messenger(fl_view_get_engine(view)),
        "easycalendar/reminders", FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(reminders, reminder_method_call,
                                              window, nullptr);
    g_object_set_data_full(G_OBJECT(window), "reminder-channel",
                           g_object_ref(reminders), g_object_unref);
    g_signal_connect(window, "focus-in-event", G_CALLBACK(reminder_focus_event),
                     nullptr);
    g_signal_connect(window, "focus-out-event", G_CALLBACK(reminder_focus_event),
                     nullptr);
    return;
  }
  gtk_drag_dest_set(GTK_WIDGET(window), GTK_DEST_DEFAULT_ALL, nullptr, 0,
                    GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets(GTK_WIDGET(window));
  g_signal_connect(window, "drag-data-received", G_CALLBACK(drag_received), channel);
}

static void my_application_open(GApplication* application, GFile** files,
                                gint count, const gchar*) {
  my_application_activate(application);
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows == nullptr) return;
  auto* window = G_OBJECT(windows->data);
  auto* paths = static_cast<GPtrArray*>(
      g_object_get_data(window, "pending-calendar-files"));
  for (gint i = 0; i < count; ++i) {
    g_autofree gchar* filename = g_file_get_path(files[i]);
    if (filename == nullptr) continue;
    g_autofree gchar* path =
        g_filename_to_utf8(filename, -1, nullptr, nullptr, nullptr);
    if (path == nullptr) continue;
    const auto length = strlen(path);
    if (length > 4 && g_ascii_strcasecmp(path + length - 4, ".ics") == 0) {
      g_ptr_array_add(paths, g_steal_pointer(&path));
    }
  }
  auto* channel = FL_METHOD_CHANNEL(g_object_get_data(window, "desktop-channel"));
  fl_method_channel_invoke_method(channel, "calendarFilesAvailable", nullptr,
                                  nullptr, nullptr, nullptr);
}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  if (MY_APPLICATION(application)->reminders) g_application_hold(application);
}

static void my_application_shutdown(GApplication* application) {
  auto* self = MY_APPLICATION(application);
  if (self->reminders) {
    while (GList* windows = gtk_application_get_windows(GTK_APPLICATION(self))) {
      gtk_widget_destroy(GTK_WIDGET(windows->data));
    }
    auto* connection = g_application_get_dbus_connection(application);
    if (self->restart && connection != nullptr &&
        !g_dbus_connection_is_closed(connection)) {
      g_autoptr(GError) error = nullptr;
      g_autoptr(GVariant) result = g_dbus_connection_call_sync(connection,
          "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
          "ReleaseName", g_variant_new("(s)", REMINDER_APPLICATION_ID),
          G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 5000, nullptr, &error);
      if (result == nullptr && !g_dbus_connection_is_closed(connection)) {
        g_warning("Could not release reminder bus name: %s", error->message);
        self->restart = false;
      }
    }
    g_application_release(application);
  }
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->dbus_register = my_application_dbus_register;
  G_APPLICATION_CLASS(klass)->dbus_unregister = my_application_dbus_unregister;
}

static void my_application_init(MyApplication*) {}

MyApplication* my_application_new(bool reminders) {
  const gchar* id = reminders ? REMINDER_APPLICATION_ID : APPLICATION_ID;
  g_set_prgname(id);
  auto* app = MY_APPLICATION(g_object_new(my_application_get_type(),
      "application-id", id, "flags",
      reminders ? G_APPLICATION_DEFAULT_FLAGS : G_APPLICATION_HANDLES_OPEN,
      nullptr));
  app->reminders = reminders;
  return app;
}

bool my_application_restart_requested(MyApplication* self) {
  return self->restart;
}
