#include "my_application.h"

#include <fcntl.h>
#include <unistd.h>

#include <cerrno>
#include <climits>
#include <cstring>

static void close_release_leases(bool keep_current) {
  const gchar* current = keep_current ? g_getenv("EASYCALENDAR_RELEASE_FD") : nullptr;
  g_autoptr(GDir) directory = g_dir_open("/proc/self/fd", 0, nullptr);
  if (directory == nullptr) return;
  while (const gchar* name = g_dir_read_name(directory)) {
    gchar* end = nullptr;
    const gint64 number = g_ascii_strtoll(name, &end, 10);
    if (*name == '\0' || *end != '\0' || number < 3 || number > INT_MAX) continue;
    g_autofree gchar* path = g_build_filename("/proc/self/fd", name, nullptr);
    g_autofree gchar* target = g_file_read_link(path, nullptr);
    if (target == nullptr ||
        strstr(target, "/.ai/desktop/releases/") == nullptr ||
        !g_str_has_suffix(target, "/lease")) continue;
    const int fd = static_cast<int>(number);
    if (g_strcmp0(current, name) == 0) {
      fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC);
    } else {
      close(fd);
    }
  }
  if (!keep_current) g_unsetenv("EASYCALENDAR_RELEASE_FD");
}

int main(int argc, char** argv) {
  bool reminders = false;
  bool options = true;
  int count = 1;
  for (int i = 1; i < argc; ++i) {
    if (options && g_str_equal(argv[i], "--reminders")) {
      reminders = true;
    } else {
      if (g_str_equal(argv[i], "--")) options = false;
      argv[count++] = argv[i];
    }
  }
  argv[count] = nullptr;
  if (reminders) {
    // Flutter's Wayland GL renderer leaves a re-shown window blank and can
    // deadlock on resize; the small card is cheap to draw in software.
    g_setenv("FLUTTER_LINUX_RENDERER", "software", TRUE);
  }
  close_release_leases(true);
  g_autoptr(MyApplication) app = my_application_new(reminders);
  const int result = g_application_run(G_APPLICATION(app), count, argv);
  const bool restart = my_application_restart_requested(app);
  g_clear_object(&app);
  close_release_leases(false);
  if (!reminders) return result;
  // EGL driver teardown can race Flutter's threads during an early quit.
  if (!restart) _exit(result);

  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  const gchar* launcher = g_getenv("EASYCALENDAR_LAUNCHER");
  if (launcher == nullptr || *launcher == '\0') launcher = executable;
  if (launcher != nullptr) {
    gchar* args[] = {const_cast<gchar*>(launcher),
                     const_cast<gchar*>("--reminders"), nullptr};
    execv(launcher, args);
  }
  g_printerr("EasyCalendar: could not restart reminders: %s\n", g_strerror(errno));
  _exit(1);
}
