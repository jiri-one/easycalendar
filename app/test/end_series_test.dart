import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/ical_fixtures.dart';

final _calendar = CalendarInfo(
  href: Uri.parse('https://fixture.invalid/personal/'),
  name: 'Personal',
);
final _december = DateTime.utc(2026, 12, 19);
final _afterDecember = DateTime.utc(2027);
final _now = DateTime.utc(2026, 12, 19, 10);
const _uid = 'end-series';
late tz.Location _prague;

CalendarSnapshot _snapshot(String raw) => CalendarSnapshot(
  [_calendar],
  [
    CalendarResource(
      calendar: _calendar.href,
      href: _calendar.href.resolve('end-series.ics'),
      etag: '"1"',
      raw: raw,
    ),
  ],
);

List<CalendarEvent> _events(String raw, DateTime first, DateTime last) =>
    EventIndex(_snapshot(raw), _prague).between(first, last);

EventResource _resource(CalendarEvent event) =>
    EventResource(event.source!.resource, event.source!, _prague);

Iterable<DateTime> _anchors(Iterable<CalendarEvent> events) =>
    events.map((event) => event.source!.anchor);

List<String> _alarm(String trigger) => [
  'BEGIN:VALARM',
  'ACTION:DISPLAY',
  'TRIGGER:$trigger',
  'DESCRIPTION:Pick up medicine',
  'END:VALARM',
];

String _allDay(String trigger, {List<String> extra = const []}) => vcalendar(
  vevent(_uid, [
    'SUMMARY:Vyzvednout Isoprinosin a Imunor',
    'DTSTART;VALUE=DATE:20261219',
    'RRULE:FREQ=DAILY;COUNT=5',
    ...extra,
    ..._alarm(trigger),
  ]),
);

List<Reminder> _reminders(String raw) => scheduleReminders(
  _snapshot(raw),
  _prague,
  from: _december.subtract(const Duration(days: 2)),
  until: _afterDecember,
);

void main() {
  setUpAll(() {
    zones.initializeTimeZones();
    _prague = tz.getLocation('Europe/Prague');
  });

  for (var index = 0; index < 5; index++) {
    test('end the five-day all-day series after day ${index + 1}', () {
      final raw = _allDay('PT11H');
      final alarms = _reminders(raw);
      expect(alarms, hasLength(5));
      final reminder = alarms[index];
      expect(reminder.trigger, _now.add(Duration(days: index)));
      final changed = _resource(reminder.event).endAfterOccurrence(_now);
      if (index == 4) {
        expect(changed, isNull);
      } else {
        expect(
          changed,
          _resource(alarms[index + 1].event)
              .mutate(null, EditScope.following, _now)
              .original,
        );
        expect(
          _reminders(changed!).map((alarm) => alarm.key),
          alarms.take(index + 1).map((alarm) => alarm.key),
        );
      }
    });
  }

  test('weekly Prague series keeps its 09:00 time through the DST change', () {
    final raw = vcalendar(
      vevent(_uid, [
        'DTSTART;TZID=Europe/Prague:20260322T090000',
        'DURATION:PT1H',
        'RRULE:FREQ=WEEKLY;UNTIL=20260412T070000Z',
      ]),
    );
    final first = DateTime.utc(2026, 3, 22);
    final last = DateTime.utc(2026, 4, 20);
    final events = _events(raw, first, last);
    final changed = _resource(events[1]).endAfterOccurrence(_now)!;
    expect(_anchors(_events(changed, first, last)).map((id) => id.toUtc()), [
      DateTime.utc(2026, 3, 22, 8),
      DateTime.utc(2026, 3, 29, 7),
    ]);
    expect(changed, contains('UNTIL=20260405T065959Z'));
  });

  test('floating times keep a floating UNTIL', () {
    final raw = vcalendar(
      vevent(_uid, [
        'DTSTART:20261219T090000',
        'DURATION:PT1H',
        'RRULE:FREQ=DAILY',
      ]),
    );
    final events = _events(raw, _december, _afterDecember);
    final changed = _resource(events[1]).endAfterOccurrence(_now)!;
    expect(
      _anchors(_events(changed, _december, _afterDecember)),
      _anchors(events.take(2)),
    );
    expect(changed, contains('UNTIL=20261221T085959\r\n'));
  });

  test('partitions dates and overrides by recurrence ID', () {
    final master = vevent(_uid, [
      'DTSTART;VALUE=DATE:20261219',
      'RRULE:FREQ=DAILY;COUNT=8',
      'RDATE;VALUE=DATE:20261217,20261230',
      'EXDATE;VALUE=DATE:20261220,20261223',
    ]);
    final earlier = vevent(_uid, [
      'RECURRENCE-ID;VALUE=DATE:20261219',
      'DTSTART;VALUE=DATE:20261228',
      'SUMMARY:Earlier ID',
    ]);
    final current = vevent(_uid, [
      'RECURRENCE-ID;VALUE=DATE:20261221',
      'DTSTART;VALUE=DATE:20261226',
      'SUMMARY:Current ID',
      'X-TEST:Keep this exactly',
    ]);
    final later = vevent(_uid, [
      'RECURRENCE-ID;VALUE=DATE:20261222',
      'DTSTART;VALUE=DATE:20261218',
      'SUMMARY:Later ID',
    ]);
    final raw = vcalendar([...master, ...earlier, ...current, ...later]);
    final first = DateTime.utc(2026, 12, 17);
    final events = _events(raw, first, _afterDecember);
    final event = events.singleWhere((event) => event.title == 'Current ID');
    final changed = _resource(event).endAfterOccurrence(_now)!;
    final kept = _events(changed, first, _afterDecember);
    expect(_anchors(kept), [
      DateTime.utc(2026, 12, 17),
      DateTime.utc(2026, 12, 21),
      DateTime.utc(2026, 12, 19),
    ]);
    expect(kept.map((event) => event.start), [
      DateTime.utc(2026, 12, 17),
      DateTime.utc(2026, 12, 26),
      DateTime.utc(2026, 12, 28),
    ]);
    final nodes = IcalDocument.parse(changed).calendars.single
        .components('VEVENT');
    expect(nodes.first.property('RDATE')!.rawValue, '20261217');
    expect(nodes.first.property('EXDATE')!.rawValue, '20261220');
    expect(nodes.skip(1).map((node) => node.serialize()), [
      '${earlier.join('\r\n')}\r\n',
      '${current.join('\r\n')}\r\n',
    ]);
  });

  test('finds a later RDATE beyond the reminder search horizon', () {
    final raw = vcalendar(
      vevent(_uid, [
        'DTSTART;VALUE=DATE:20261219',
        'RDATE;VALUE=DATE:20401219',
      ]),
    );
    final event = _events(raw, _december, _afterDecember).single;
    final changed = _resource(event).endAfterOccurrence(_now)!;
    expect(changed, isNot(contains('RDATE')));
    expect(changed, contains('DTSTART;VALUE=DATE:20261219'));
  });

  test(
    'the last occurrence with only excluded rule dates after it is a no-op',
    () {
      final raw = _allDay(
        'PT11H',
        extra: ['EXDATE;VALUE=DATE:20261222,20261223'],
      );
      final events = _events(raw, _december, _afterDecember);
      expect(events, hasLength(3));
      expect(_resource(events.last).endAfterOccurrence(_now), isNull);
    },
  );

  for (final (label, raw) in [
    (
      'an excluded RDATE',
      vcalendar(
        vevent(_uid, [
          'DTSTART;VALUE=DATE:20261219',
          'RDATE;VALUE=DATE:20261220',
          'EXDATE;VALUE=DATE:20261220',
        ]),
      ),
    ),
    (
      'a cancelled override',
      vcalendar([
        ...vevent(_uid, [
          'DTSTART;VALUE=DATE:20261219',
          'RRULE:FREQ=DAILY;COUNT=2',
        ]),
        ...vevent(_uid, [
          'RECURRENCE-ID;VALUE=DATE:20261220',
          'DTSTART;VALUE=DATE:20261220',
          'STATUS:CANCELLED',
        ]),
      ]),
    ),
  ]) {
    test('the last occurrence with only $label after it is a no-op', () {
      final event = _events(raw, _december, _afterDecember).single;
      expect(_resource(event).endAfterOccurrence(_now), isNull);
    });
  }

  for (final (start, rule, anchor) in [
    ('DTSTART:20260328T023000', 'FREQ=DAILY', DateTime.utc(2026, 3, 28, 1, 30)),
    (
      'DTSTART;TZID=Europe/Prague:20260329T014000',
      'FREQ=MINUTELY;INTERVAL=40;COUNT=6',
      DateTime.utc(2026, 3, 29, 1),
    ),
  ]) {
    test('a cut the spring clock change would misplace is refused: $rule', () {
      final raw = vcalendar(
        vevent(_uid, [start, 'RRULE:$rule', 'DURATION:PT10M']),
      );
      final event = _events(
        raw,
        DateTime.utc(2026, 3, 28),
        DateTime.utc(2026, 4),
      ).singleWhere((event) => event.source!.anchor == anchor);
      expect(
        () => _resource(event).endAfterOccurrence(_now),
        throwsA(isA<UnsupportedEventEdit>()),
      );
    });
  }

  test('an alarm the day before keeps the occurrence that owns it', () {
    final raw = _allDay('-PT13H');
    final reminders = _reminders(raw);
    final reminder = reminders[1];
    expect(reminder.trigger, _now);
    expect(reminder.event.start, DateTime.utc(2026, 12, 20));
    final changed = _resource(reminder.event).endAfterOccurrence(_now)!;
    expect(
      _reminders(changed).map((alarm) => alarm.key),
      reminders.take(2).map((alarm) => alarm.key),
    );
  });

  test('multiple rules are refused before truncation', () {
    final raw = _allDay('PT11H', extra: ['RRULE:FREQ=WEEKLY']);
    final event = _events(
      raw,
      _december,
      _december.add(const Duration(days: 1)),
    ).single;
    expect(
      () => _resource(event).endAfterOccurrence(_now),
      throwsA(isA<UnsupportedEventEdit>()),
    );
  });
}
