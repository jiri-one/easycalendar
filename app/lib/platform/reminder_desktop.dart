import 'dart:io';

import 'package:flutter/services.dart';

const reminderChannel = MethodChannel('easycalendar/reminders');

Future<void> playReminderSound() async {
  try {
    await Process.start(
      Platform.environment['EASYCALENDAR_REMINDER_SOUND'] ??
          'canberra-gtk-play',
      ['-i', 'message-new-instant'],
      mode: ProcessStartMode.detached,
    );
  } on ProcessException {
    return;
  }
}

Future<void> startReminders() async {
  try {
    await Process.start(
      Platform.environment['EASYCALENDAR_LAUNCHER'] ??
          Platform.resolvedExecutable,
      ['--reminders'],
      mode: ProcessStartMode.detached,
    );
  } on ProcessException {
    return;
  }
}
