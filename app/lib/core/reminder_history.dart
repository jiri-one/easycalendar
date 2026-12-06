import 'package:timezone/timezone.dart' as tz;

import 'reminders.dart';

const reminderTick = Duration(seconds: 15);
const reminderCatchUp = Duration(hours: 24);

enum ReminderDisposition { shown, snoozed, dismissed }

class ReminderMark {
  const ReminderMark(this.disposition, {this.until});

  static const shown = ReminderMark(ReminderDisposition.shown);
  static const dismissed = ReminderMark(ReminderDisposition.dismissed);

  final ReminderDisposition disposition;
  final DateTime? until;
}

class ReminderClock {
  DateTime? _wall;
  Duration? _monotonic;

  bool sample(DateTime now, Duration elapsed) {
    final previousWall = _wall;
    final previousElapsed = _monotonic;
    _wall = now;
    _monotonic = elapsed;
    if (previousWall == null || previousElapsed == null) return false;
    final interval = elapsed - previousElapsed;
    return interval > reminderTick * 2 ||
        (now.difference(previousWall) - interval).abs() >
            const Duration(seconds: 5);
  }
}

DateTime reminderSearchStart(DateTime now, Map<String, ReminderMark> marks) {
  final recent = now.subtract(reminderCatchUp);
  // An evening alarm can precede a dose by nearly 48 hours.
  var start = now.subtract(const Duration(hours: 49));
  for (final entry in marks.entries) {
    final until = entry.value.until;
    if (until == null || until.isBefore(recent)) continue;
    final trigger = Reminder.triggerInKey(entry.key);
    if (trigger != null && trigger.isBefore(start)) start = trigger;
  }
  return start;
}

List<Reminder> dueReminders(
  List<Reminder> reminders,
  Map<String, ReminderMark> marks, {
  required tz.Location zone,
  required DateTime now,
  required DateTime? checkedAt,
  required Set<String> visible,
}) {
  final recent = now.subtract(reminderCatchUp);
  final liveSince =
      checkedAt != null &&
          !checkedAt.isAfter(now) &&
          now.difference(checkedAt) <= reminderTick * 2
      ? checkedAt
      : null;
  return [
    for (final reminder in reminders)
      if (_isDue(
        reminder,
        marks[reminder.key],
        zone,
        now,
        recent,
        liveSince,
        visible,
      ))
        reminder,
  ]..sort((a, b) {
    final first = marks[a.key]?.until ?? a.trigger;
    final second = marks[b.key]?.until ?? b.trigger;
    final byTime = first.compareTo(second);
    return byTime == 0 ? a.key.compareTo(b.key) : byTime;
  });
}

bool _isDue(
  Reminder reminder,
  ReminderMark? mark,
  tz.Location zone,
  DateTime now,
  DateTime recent,
  DateTime? liveSince,
  Set<String> visible,
) {
  if (mark?.disposition == ReminderDisposition.dismissed) return false;
  final at = mark?.until ?? reminder.trigger;
  if (at.isAfter(now)) return false;
  if (reminder.isEvening) return reminder.eventEnd(zone).isAfter(now);
  if (at.isBefore(recent)) return false;
  return mark?.disposition == ReminderDisposition.snoozed ||
      visible.contains(reminder.key) ||
      reminder.isDose ||
      reminder.eventEnd(zone).isAfter(now) ||
      liveSince != null && !at.isBefore(liveSince);
}
