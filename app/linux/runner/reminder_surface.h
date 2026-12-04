#ifndef EASYCALENDAR_REMINDER_SURFACE_H_
#define EASYCALENDAR_REMINDER_SURFACE_H_

#include <gtk/gtk.h>

using ReminderLimitChanged = void (*)(GtkWindow* window, gint limit);

void reminder_surface_initialize(GtkWindow* window,
                                 ReminderLimitChanged limit_changed);
void reminder_surface_update(GtkWindow* window, bool visible, gint64 height);
void reminder_surface_focus(GtkWindow* window);
gint reminder_surface_limit(GtkWindow* window);

#endif
