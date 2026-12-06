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
  var start = recent.subtract(const Duration(hours: 1));
  for (final entry in marks.entries) {
    final until = entry.value.until;
    if (until == null || until.isBefore(recent)) continue;
    final trigger = Reminder.triggerInKey(entry.key);
    if (trigger != null && trigger.isBefore(start)) start = trigger;
  }
  return start;
}

Reminder? nextReminder(
  List<Reminder> candidates,
  Map<String, ReminderMark> marks, {
  required tz.Location zone,
  required DateTime now,
}) {
  final doses = _doseTriggers(candidates);
  Reminder? next;
  DateTime? nextTime;
  for (final reminder in candidates) {
    final mark = marks[reminder.key];
    if (mark?.disposition == ReminderDisposition.dismissed) continue;
    final at = mark?.until ?? reminder.trigger;
    if (!at.isAfter(now) ||
        nextTime != null && !at.isBefore(nextTime) ||
        _outlived(reminder, at, zone, doses)) {
      continue;
    }
    next = reminder;
    nextTime = at;
  }
  return next;
}

Map<String, DateTime> _doseTriggers(List<Reminder> reminders) {
  final first = <String, DateTime>{};
  for (final reminder in reminders) {
    if (reminder.isEvening) continue;
    first.update(
      reminder.occurrence,
      (known) => reminder.trigger.isBefore(known) ? reminder.trigger : known,
      ifAbsent: () => reminder.trigger,
    );
  }
  return first;
}

// A heads-up ends with its dose, or when the dose's own reminder arrives.
bool _outlived(
  Reminder reminder,
  DateTime at,
  tz.Location zone,
  Map<String, DateTime> doses,
) {
  if (!reminder.isEvening) return false;
  if (!at.isBefore(reminder.eventEnd(zone))) return true;
  final dose = doses[reminder.occurrence];
  return dose != null && !dose.isAfter(at);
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
  final doses = _doseTriggers(reminders);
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
        doses,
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
  Map<String, DateTime> doses,
) {
  if (mark?.disposition == ReminderDisposition.dismissed) return false;
  final at = mark?.until ?? reminder.trigger;
  if (at.isAfter(now)) return false;
  if (reminder.isEvening) return !_outlived(reminder, now, zone, doses);
  if (at.isBefore(recent)) return false;
  return mark?.disposition == ReminderDisposition.snoozed ||
      visible.contains(reminder.key) ||
      reminder.isDose ||
      reminder.eventEnd(zone).isAfter(now) ||
      liveSince != null && !at.isBefore(liveSince);
}
