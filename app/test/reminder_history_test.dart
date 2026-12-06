import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/reminder_history.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:easycalendar/data/reminder_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:timezone/timezone.dart' as tz;

void main() {
  final now = DateTime.utc(2026, 12, 3, 10);
  final calendar = CalendarInfo(
    href: Uri.parse('https://example.invalid/cal/'),
    name: 'Test',
  );

  Reminder alarm(String name, Duration ago, Duration end) => Reminder(
    event: CalendarEvent(
      calendar: calendar,
      start: now.subtract(ago),
      end: now.add(end),
      allDay: false,
      title: name,
    ),
    trigger: now.subtract(ago),
    alarmIdentity: name,
  );

  test(
    'catch-up skips ended and old reminders but preserves explicit snoozes',
    () {
      final events = [
        alarm('ongoing', const Duration(hours: 23), const Duration(hours: 1)),
        alarm('ended', const Duration(minutes: 5), const Duration(minutes: -1)),
        alarm('old', const Duration(hours: 25), const Duration(hours: 1)),
        alarm(
          'dismissed',
          const Duration(minutes: 30),
          const Duration(hours: 1),
        ),
        alarm(
          'snoozed',
          const Duration(minutes: 20),
          const Duration(minutes: -1),
        ),
        alarm(
          'pending snooze',
          const Duration(minutes: 25),
          const Duration(hours: 1),
        ),
      ];
      final due = dueReminders(
        events,
        {
          events[3].key: ReminderMark.dismissed,
          events[4].key: ReminderMark(
            ReminderDisposition.snoozed,
            until: now.subtract(const Duration(minutes: 5)),
          ),
          events[5].key: ReminderMark(
            ReminderDisposition.snoozed,
            until: now.add(const Duration(minutes: 5)),
          ),
        },
        zone: tz.UTC,
        now: now,
        checkedAt: null,
        visible: {},
      );
      expect(due, [events[0], events[4]]);
    },
  );

  test(
    'a live tick can show an instantaneous event and keep a visible one',
    () {
      final justStarted = alarm(
        'now',
        const Duration(seconds: 4),
        Duration.zero,
      );
      final visible = alarm(
        'visible',
        const Duration(minutes: 5),
        Duration.zero,
      );
      final reminders = [justStarted, visible];
      final marks = {visible.key: ReminderMark.shown};
      List<Reminder> pick(DateTime? checkedAt) => dueReminders(
        reminders,
        marks,
        zone: tz.UTC,
        now: now,
        checkedAt: checkedAt,
        visible: {visible.key},
      );
      expect(pick(now.subtract(reminderTick)), [visible, justStarted]);
      expect(pick(null), [visible]);
    },
  );

  test('a snoozed reminder keeps its delivery time across later ticks', () {
    final event = alarm(
      'snoozed',
      const Duration(hours: 26),
      const Duration(hours: 1),
    );
    final delivery = now.subtract(const Duration(minutes: 5));
    final marks = {
      event.key: ReminderMark(ReminderDisposition.snoozed, until: delivery),
    };
    expect(reminderSearchStart(now, marks), event.trigger);
    expect(
      dueReminders(
        [event],
        marks,
        zone: tz.UTC,
        now: now,
        checkedAt: null,
        visible: {},
      ),
      [event],
    );
    marks[event.key] = ReminderMark(ReminderDisposition.shown, until: delivery);
    final later = now.add(reminderTick);
    expect(reminderSearchStart(later, marks), event.trigger);
    expect(
      dueReminders(
        [event],
        marks,
        zone: tz.UTC,
        now: later,
        checkedAt: now,
        visible: {event.key},
      ),
      [event],
    );
  });

  test('the next reminder skips a heads-up that its dose has outlived', () {
    final dose = CalendarEvent(
      calendar: calendar,
      start: now.add(const Duration(hours: 3)),
      end: now.add(const Duration(hours: 3, minutes: 30)),
      allDay: false,
      title: 'Dose',
    );
    Reminder evening(Duration trigger) => Reminder(
      event: dose,
      trigger: now.add(trigger),
      alarmIdentity: 'evening',
      isEvening: true,
    );
    final ahead = evening(const Duration(hours: 2));
    final snoozed = evening(const Duration(hours: -1));
    final ordinary = alarm(
      'ordinary',
      const Duration(hours: -5),
      const Duration(hours: 6),
    );
    final marks = {
      snoozed.key: ReminderMark(
        ReminderDisposition.snoozed,
        until: now.add(const Duration(hours: 4)),
      ),
    };
    Reminder? next(List<Reminder> candidates) =>
        nextReminder(candidates, marks, zone: tz.UTC, now: now);
    expect(next([snoozed, ordinary]), ordinary);
    expect(next([snoozed, ahead, ordinary]), ahead);
    expect(next([snoozed]), isNull);
  });

  test('the list and the preview end a heads-up when its dose arrives', () {
    final dose = CalendarEvent(
      calendar: calendar,
      start: now.add(const Duration(hours: 3)),
      end: now.add(const Duration(hours: 3, minutes: 30)),
      allDay: false,
      title: 'Dose',
    );
    final own = Reminder(
      event: dose,
      trigger: dose.start,
      alarmIdentity: 'own',
    );
    final evening = Reminder(
      event: dose,
      trigger: now.subtract(const Duration(hours: 9)),
      alarmIdentity: 'evening',
      isEvening: true,
    );
    final marks = {
      evening.key: ReminderMark(
        ReminderDisposition.snoozed,
        until: dose.start.add(const Duration(minutes: 3)),
      ),
    };
    final later = dose.start.add(const Duration(minutes: 4));
    List<Reminder> due(List<Reminder> candidates) => dueReminders(
      candidates,
      marks,
      zone: tz.UTC,
      now: later,
      checkedAt: null,
      visible: {},
    );
    Reminder? next(List<Reminder> candidates) =>
        nextReminder(candidates, marks, zone: tz.UTC, now: now);
    expect(due([evening, own]), [own]);
    expect(due([evening]), [evening]);
    expect(next([evening, own]), own);
    expect(next([evening]), evening);
  });

  test('the wall clock detects suspend, a rewind and an overdue timer', () {
    final clock = ReminderClock();
    expect(clock.sample(now, Duration.zero), isFalse);
    expect(clock.sample(now.add(reminderTick), reminderTick), isFalse);
    expect(
      clock.sample(now.add(const Duration(hours: 1)), reminderTick * 2),
      isTrue,
    );
    expect(clock.sample(now, reminderTick * 3), isTrue);
    expect(
      clock.sample(
        now.add(const Duration(minutes: 2)),
        reminderTick * 3 + const Duration(minutes: 2),
      ),
      isTrue,
    );
  });

  test(
    'snoozes and progress survive reopening, then expire by age and account',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'reminder-history-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final database = path.join(directory.path, 'state.sqlite');
      final store = ReminderStore(database);
      final until = now.add(const Duration(minutes: 5));
      store.save('one', now, {
        'dismissed': ReminderMark.dismissed,
        'snoozed': ReminderMark(ReminderDisposition.snoozed, until: until),
      }, checkpoint: true);
      store.close();

      final reopened = ReminderStore(database);
      addTearDown(reopened.close);
      expect(reopened.marks('one')['snoozed']?.until, until);
      expect(
        reopened.marks('one')['dismissed']?.disposition,
        ReminderDisposition.dismissed,
      );
      expect(reopened.checkedAt('one'), now);
      expect(reopened.checkedAt('two'), isNull);
      expect(reopened.marks('two'), isEmpty);
      final later = now.add(
        ReminderStore.retention + const Duration(minutes: 1),
      );
      reopened.save('two', later, {}, checkpoint: true);
      expect(reopened.marks('one'), isEmpty);
      expect(reopened.checkedAt('one'), isNull);
      expect(reopened.checkedAt('two'), later);
    },
  );
}
