import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/mcp/errors.dart';
import 'package:easycalendar/mcp/event_input.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

void main() {
  zones.initializeTimeZones();
  final calendar = Uri.parse('https://fixture.invalid/c/');
  final prague = tz.getLocation('Europe/Prague');
  EventDraft draft(Json input) =>
      eventDraft(input, calendar, prague, const CalendarPreferences());

  test('preserves local recurrence times and rejects daylight-saving gaps', () {
    final timed = draft({
      'title': 'Timed',
      'start': '2026-03-28T07:30',
      'timeZone': 'Europe/Prague',
      'repeat': {'preset': 'daily', 'until': '2026-03-29'},
      'reminders': [
        {'secondsBefore': 0},
      ],
    });
    expect(timed.times.tzid, 'Europe/Prague');
    expect(timed.times.start, DateTime.utc(2026, 3, 28, 7, 30));
    expect(timed.rule, 'FREQ=DAILY;UNTIL=20260329T215959Z');
    expect(timed.alarms.single.before, Duration.zero);
    expect(
      () => draft({'title': 'Gap', 'start': '2026-03-29T02:30'}),
      throwsA(
        isA<ToolFailure>().having(
          (error) => error.code,
          'code',
          'invalid_input',
        ),
      ),
    );
  });

  test('maps exclusive all-day ends and reminders at a clock time', () {
    final allDay = draft({
      'title': 'All day',
      'start': '2026-12-02',
      'reminders': [
        {'at': '09:00'},
        {'daysBefore': 2, 'at': '08:30'},
      ],
    });
    expect(allDay.times.allDay, isTrue);
    expect(allDay.times.end, DateTime.utc(2026, 12, 3));
    expect(allDay.alarms.map((alarm) => alarm.before), [
      const Duration(hours: -9),
      const Duration(days: 1, hours: 15, minutes: 30),
    ]);
  });
}
