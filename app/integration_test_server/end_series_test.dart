import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:easycalendar/data/reminder_calendar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../test/support/ical_fixtures.dart';
import 'fixtures.dart';

class _TestPasswords implements PasswordStore {
  @override
  Future<String?> read(String key) async => testPassword;

  @override
  Future<void> write(String key, String value) =>
      throw UnsupportedError('write');

  @override
  Future<void> delete(String key) => throw UnsupportedError('delete');
}

void main() {
  setUpAll(zones.initializeTimeZones);

  for (final (label, base) in [
    ('directly', endpoint),
    if (useCaddy) ('through Caddy', testDav),
  ]) {
    test('the reminder writer ends and undoes a series $label', () async {
      final httpClient = http.Client();
      addTearDown(httpClient.close);
      final dav = connect(httpClient, url: base);
      final calendar = testCalendar('personal', base: base);
      final uid = randomCalendarUid();
      final href = calendar.resolve('$uid.ics');
      addTearDown(() async {
        final stored = await dav.getResourceForWrite(calendar, href);
        if (stored != null) await dav.deleteResource(stored);
      });
      await putNewEvent(
        httpClient,
        href,
        vcalendar(
          vevent(uid, [
            'SUMMARY:Pick up medicine',
            'DTSTART;VALUE=DATE:20261219',
            'RRULE:FREQ=DAILY;COUNT=5',
            'RDATE;VALUE=DATE:20261224',
            'X-TEST:Preserve this line',
            'BEGIN:VALARM',
            'ACTION:DISPLAY',
            'TRIGGER:PT11H',
            'DESCRIPTION:Pick up medicine',
            'END:VALARM',
          ]),
        ),
      );
      final before = (await dav.getResourceForWrite(calendar, href))!;

      final directory = await Directory.systemTemp.createTemp(
        'easycalendar-end-series-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final now = DateTime.utc(2026, 12, 20, 10);
      final reminderCalendar = ReminderCalendar(
        directory.path,
        _TestPasswords(),
        httpClient,
        now: () => now,
      );
      addTearDown(reminderCalendar.close);
      final account = dav.account;
      await reminderCalendar.configure(account);
      await reminderCalendar.sync(account);
      final profile = (
        account: account,
        preferences: const CalendarPreferences(),
        calendars: <CalendarInfo>[],
      );
      final zone = tz.getLocation('Europe/Prague');
      Future<List<Reminder>> reminders() async => scheduleReminders(
        (await reminderCalendar.snapshot(profile)).calendar,
        zone,
        from: DateTime.utc(2026, 12, 19),
        until: DateTime.utc(2026, 12, 26),
      ).where((r) => r.event.source?.uid == uid).toList();

      final original = await reminders();
      expect(original, hasLength(6));
      final source = original
          .singleWhere((r) => r.trigger == now)
          .event
          .source!;
      final undo = await reminderCalendar.write(
        account,
        zone,
        (writer) => writer.endSeriesAfter(source),
      );
      expect(undo, isNotNull);
      expect(
        (await reminders()).map((r) => r.key),
        original.take(2).map((r) => r.key),
      );
      final ended = (await dav.getResourceForWrite(calendar, href))!;
      expect(ended.raw, contains('RRULE:FREQ=DAILY;COUNT=2'));
      expect(ended.raw, contains('X-TEST:Preserve this line'));
      expect(ended.raw, isNot(contains('RDATE')));

      await reminderCalendar.write(
        account,
        zone,
        (writer) => writer.undoEndSeries(undo!),
      );
      expect(
        (await dav.getResourceForWrite(calendar, href))!.bytes,
        before.bytes,
      );
      expect((await reminders()).map((r) => r.key), original.map((r) => r.key));
    });
  }
}
