#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <glib/gstdio.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void desktop_method_call(FlMethodChannel*, FlMethodCall* call,
                                gpointer window) {
  const gchar* method = fl_method_call_get_name(call);
  if (g_str_equal(method, "getDesktopFont")) {
    g_autofree gchar* name = nullptr;
    g_object_get(gtk_widget_get_settings(GTK_WIDGET(window)), "gtk-font-name",
                 &name, nullptr);
    g_autoptr(PangoFontDescription) font =
        name == nullptr ? nullptr : pango_font_description_from_string(name);
    const gchar* family =
        font == nullptr ? nullptr : pango_font_description_get_family(font);
    g_autoptr(FlValue) value =
        family == nullptr ? fl_value_new_null() : fl_value_new_string(family);
    fl_method_call_respond_success(call, value, nullptr);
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
  } else if (g_str_equal(method, "closeWindow")) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    gtk_window_close(GTK_WINDOW(window));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

static void close_prepared(GObject* object, GAsyncResult* result,
                           gpointer data) {
  auto* window = GTK_WINDOW(data);
  g_autoptr(FlMethodResponse) response =
      fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(object), result,
                                             nullptr);
  g_object_set_data(G_OBJECT(window), "close-pending", nullptr);
  if (response != nullptr && FL_IS_METHOD_SUCCESS_RESPONSE(response)) {
    FlValue* value =
        fl_method_success_response_get_result(
            FL_METHOD_SUCCESS_RESPONSE(response));
    if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
        fl_value_get_bool(value)) {
      g_object_set_data(G_OBJECT(window), "close-approved", GINT_TO_POINTER(1));
      gtk_window_close(window);
    }
  }
  g_object_unref(window);
}

static gboolean prepare_close(GtkWidget* window, GdkEvent*,
                              FlMethodChannel* channel) {
  if (g_object_get_data(G_OBJECT(window), "close-approved") != nullptr) {
    return FALSE;
  }
  if (g_object_get_data(G_OBJECT(window), "close-pending") == nullptr) {
    g_object_set_data(G_OBJECT(window), "close-pending", GINT_TO_POINTER(1));
    fl_method_channel_invoke_method(channel, "prepareClose", nullptr, nullptr,
                                    close_prepared, g_object_ref(window));
  }
  return TRUE;
}

static void first_frame_cb(FlView* view, GtkWindow* window) {
  gtk_widget_show(GTK_WIDGET(window));
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static void my_application_activate(GApplication* application) {
  auto* gtk_application = GTK_APPLICATION(application);
  if (GtkWindow* existing = gtk_application_get_active_window(gtk_application)) {
    gtk_window_present(existing);
    return;
  }

  auto* window = GTK_WINDOW(gtk_application_window_new(gtk_application));
  gtk_window_set_title(window, "EasyCalendar");
  gtk_window_set_default_size(window, 1280, 860);
  gtk_widget_set_size_request(GTK_WIDGET(window), 640, 480);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  FlView* view = fl_view_new(project);
  const GdkRGBA background{1, 1, 1, 1};
  fl_view_set_background_color(view, &background);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect(view, "first-frame", G_CALLBACK(first_frame_cb), window);
  gtk_widget_realize(GTK_WIDGET(view));
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "easycalendar/desktop", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, desktop_method_call, window,
                                            nullptr);
  g_object_set_data_full(G_OBJECT(window), "desktop-channel", g_object_ref(channel),
                         g_object_unref);
  g_signal_connect(window, "delete-event", G_CALLBACK(prepare_close), channel);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
}

static void my_application_init(MyApplication*) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, nullptr));
}
