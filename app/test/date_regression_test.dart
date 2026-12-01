import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_zones.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

final calendar = CalendarInfo(
  href: Uri.parse('http://127.0.0.1:18142/qa/'),
  name: 'QA',
);

CalendarResource fixture(String name) => CalendarResource.bytes(
  calendar: calendar.href,
  href: calendar.href.resolve('$name.ics'),
  etag: '"qa"',
  bytes: File('test/fixtures/phase4/$name.ics').readAsBytesSync(),
);

DateTime date(String value) => DateTime.parse(
  value.length == 11 ? '${value.substring(0, 10)}T00:00:00Z' : value,
);
EventIndex index(List<CalendarResource> resources, [String zone = 'UTC']) =>
    EventIndex(CalendarSnapshot([calendar], resources), tz.getLocation(zone));

void main() {
  setUpAll(zones.initializeTimeZones);

  test('identical embedded zone definitions share a lazy resolver across resources', () async {
    final raw = File('test/fixtures/invitations/outlook.ics')
        .readAsStringSync();
    final root = IcalDocument.parse(raw).calendars.single;
    final other = IcalDocument.parse(raw).calendars.single;
    final id = root.components('VTIMEZONE').single.property('TZID')!.text;
    final first = CalendarZones(root).resolve(id)!;
    final second = CalendarZones(other).resolve(id)!;
    expect(identical(first, second), isTrue);
    expect(first.transitionAt, isEmpty);
    expect(
      tz.TZDateTime(first, 2026, 7, 15, 9).toUtc(),
      DateTime.utc(2026, 7, 15, 13),
    );
    expect(
      tz.TZDateTime(first, 2096, 1, 15, 9).toUtc(),
      DateTime.utc(2096, 1, 15, 14),
    );

    final rawObject = root.setting('METHOD', null).serialize();
    final item = CalendarResource(
      calendar: calendar.href,
      href: calendar.href.resolve('embedded.ics'),
      etag: '"1"',
      raw: rawObject,
    );
    final one = await index([item])
        .windowInWorker(DateTime.utc(2026, 12, 8), DateTime.utc(2026, 12, 9));
    final two = await index([item])
        .windowInWorker(DateTime.utc(2026, 12, 8), DateTime.utc(2026, 12, 9));
    expect(one.events.single.start.toUtc(), DateTime.utc(2026, 12, 8, 14));
    expect(two.events.single.start.toUtc(), one.events.single.start.toUtc());
  });

  test(
    'editor opens and updates an Outlook wall time with the resource zone',
    () {
      final raw = File('test/fixtures/invitations/outlook.ics')
          .readAsStringSync();
      final root = IcalDocument.parse(raw).calendars.single
          .setting('METHOD', null);
      final resource = CalendarResource(
        calendar: calendar.href,
        href: calendar.href.resolve('outlook.ics'),
        etag: '"1"',
        raw: root.serialize(),
      );
      final local = tz.getLocation('Europe/Prague');
      final event = index(
        [resource],
        local.name,
      ).between(DateTime.utc(2026, 12, 8), DateTime.utc(2026, 12, 9)).single;
      final before = EventDraft.forEvent(event, local);
      expect(before.times.start.hour, 9);
      final times = before.times;
      final after = EventDraft(
        calendar: before.calendar,
        title: before.title,
        location: before.location,
        notes: before.notes,
        alarms: before.alarms,
        rule: before.rule,
        times: EventTimes(
          times.start.add(const Duration(hours: 1)),
          times.end.add(const Duration(hours: 1)),
          allDay: false,
          tzid: times.tzid,
          zones: times.zones,
        ),
      );
      final changed = EventResource(resource, event.source!, local)
          .mutate(EventPatch(before, after), EditScope.all, DateTime.utc(2026))
          .original!;
      final edited = IcalDocument.parse(changed).calendars.single;
      final start = edited.components('VEVENT').single.property('DTSTART')!;
      expect(start.rawValue, '20261208T100000');
      expect(
        CalendarZones(edited).date(start, local).instant(),
        DateTime.utc(2026, 12, 8, 15),
      );
      expect(
        edited.components('VTIMEZONE').single.serialize(),
        root.components('VTIMEZONE').single.serialize(),
      );
    },
  );

  test(
    'a one-day event across the autumn clock change reaches the next week',
    () {
      final overnight = CalendarResource(
        calendar: calendar.href,
        href: calendar.href.resolve('overnight.ics'),
        etag: '"qa"',
        raw: [
          'BEGIN:VCALENDAR',
          'VERSION:2.0',
          'BEGIN:VEVENT',
          'UID:overnight',
          'DTSTAMP:20261001T000000Z',
          'SUMMARY:Overnight',
          'DTSTART;TZID=Europe/Prague:20261018T001500',
          'DURATION:P1D',
          'RRULE:FREQ=WEEKLY;COUNT=2',
          'END:VEVENT',
          'END:VCALENDAR',
          '',
        ].join('\r\n'),
      );
      final week = index(
        [overnight],
        'Europe/Prague',
      ).between(DateTime.utc(2026, 10, 26), DateTime.utc(2026, 11, 2));
      expect(week.single.start.toUtc(), DateTime.utc(2026, 10, 24, 22, 15));
      expect(week.single.end.toUtc(), DateTime.utc(2026, 10, 25, 23, 15));
    },
  );

  test('a new event in the spring-forward gap cannot end before it starts', () {
    final prague = tz.getLocation('Europe/Prague');
    EventDraft slot(int startHour, int startMinute) => EventDraft(
      calendar: calendar.href,
      title: 'Week slot',
      times: EventTimes(
        DateTime.utc(2026, 3, 29, startHour, startMinute),
        DateTime.utc(2026, 3, 29, 3),
        allDay: false,
        tzid: prague.name,
      ),
    );
    expect(
      () => newCalendarEvent(
        slot(2, 30),
        'gap',
        DateTime.utc(2026, 3, 1),
        prague,
      ),
      throwsA(isA<UnsupportedEventEdit>()),
    );
    expect(
      newCalendarEvent(
        slot(1, 30),
        'before',
        DateTime.utc(2026, 3, 1),
        prague,
      ).components('VEVENT').single.property('DTEND')?.rawValue,
      '20260329T030000',
    );
  });

  test('TZID headers quote only reserved parameter separators', () {
    final now = DateTime.utc(2026);
    expect(
      EventTimes(
        now,
        now,
        allDay: false,
        tzid: 'Europe/Prague',
      ).header('DTSTART'),
      'DTSTART;TZID=Europe/Prague',
    );
    expect(
      EventTimes(
        now,
        now,
        allDay: false,
        tzid: 'Custom: Zone',
      ).header('DTSTART'),
      'DTSTART;TZID="Custom: Zone"',
    );
  });
  final cases = [
    (
      'secondly-hangs',
      '2024-01-01',
      '2024-01-02',
      'UTC',
      ['2024-01-01T00:00:00Z', '2024-01-01T00:00:04Z'],
    ),
    (
      'setpos-negative-time',
      '2024-01-01',
      '2024-04-01',
      'UTC',
      ['2024-01-02T10:00:00Z', '2024-02-02T10:00:00Z', '2024-03-02T10:00:00Z'],
    ),
    (
      'weekno-negative',
      '2025-01-01',
      '2028-01-01',
      'UTC',
      ['2025-12-22T09:00:00Z', '2026-12-28T09:00:00Z', '2027-12-27T09:00:00Z'],
    ),
    (
      'weekno-positive-interval',
      '2022-01-01',
      '2027-01-01',
      'UTC',
      ['2022-01-03T09:00:00Z', '2024-01-01T09:00:00Z', '2025-12-29T09:00:00Z'],
    ),
    (
      'floating-until-gap-wall',
      '2024-03-31',
      '2024-04-01',
      'Europe/Prague',
      ['2024-03-30T23:00:00Z'],
    ),
    (
      'gap-count-prague',
      '2024-03-29',
      '2024-04-03',
      'UTC',
      [
        '2024-03-29T01:30:00Z',
        '2024-03-30T01:30:00Z',
        '2024-03-31T01:30:00Z',
        '2024-04-01T00:30:00Z',
      ],
    ),
    (
      'embedded-known-tzid',
      '2024-07-01',
      '2024-07-04',
      'UTC',
      ['2024-07-01T07:00:00Z', '2024-07-02T07:00:00Z'],
    ),
  ];
  for (final (name, from, to, zone, expected) in cases) {
    test(name, () {
      final result = index([
        fixture(name),
      ], zone).window(date('${from}Z'), date('${to}Z'));
      expect(result.truncated, isFalse);
      expect(
        result.events.map((event) => event.start.toUtc()),
        expected.map(date),
      );
    });
  }

  test(
    'worker queries keep working when another index takes its place',
    () async {
      final weekly = index([fixture('weekno-negative')]);
      final gap = index([fixture('gap-count-prague')]);
      Future<List<DateTime>> starts(
        EventIndex index,
        String from,
        String to,
      ) async => [
        for (final event in (await index.windowInWorker(
          date('${from}Z'),
          date('${to}Z'),
        )).events)
          event.start.toUtc(),
      ];
      final first = await starts(weekly, '2025-01-01', '2028-01-01');
      expect(await starts(gap, '2024-03-29', '2024-04-03'), hasLength(4));
      expect(await starts(weekly, '2025-01-01', '2028-01-01'), first);
      expect(
        (await weekly.searchInWorker(
          'Master',
          date('2026-12-01Z'),
        )).single.start.toUtc(),
        date('2026-12-28T09:00:00Z'),
      );
    },
  );

  test('an index built in the worker answers like one built here', () async {
    final resources = [fixture('weekno-negative'), fixture('gap-count-prague')];
    final zone = tz.getLocation('Europe/Prague');
    final local = index(resources, 'Europe/Prague');
    final built = await EventIndex.buildInWorker(
      CalendarSnapshot([calendar], resources),
      zone,
    );
    final from = date('2024-01-01Z');
    final to = date('2028-01-01Z');
    List<DateTime> starts(List<CalendarEvent> events) => [
      for (final event in events) event.start.toUtc(),
    ];
    final expected = starts(local.between(from, to));
    expect(expected, isNotEmpty);
    expect(starts(built.between(from, to)), expected);
    expect(starts((await built.windowInWorker(from, to)).events), expected);

    final other = await EventIndex.buildInWorker(
      CalendarSnapshot([calendar], [fixture('gap-count-prague')]),
      zone,
    );
    expect(
      starts((await other.windowInWorker(from, to)).events),
      starts(
        index([fixture('gap-count-prague')], 'Europe/Prague').between(from, to),
      ),
    );
    expect(starts((await built.windowInWorker(from, to)).events), expected);
  });

  test(
    'dense recurrence reports the window cap and search prefers today',
    () async {
      final input = fixture('dense-day-cap');
      final parsed = index([input]);
      final result = await parsed.windowInWorker(
        date('2024-01-01Z'),
        date('2024-01-02Z'),
      );
      expect(result.events, hasLength(21600));
      expect(result.truncated, isFalse);
      final ongoing = CalendarResource(
        calendar: input.calendar,
        href: input.href,
        etag: input.etag,
        raw: input.raw.replaceFirst('COUNT=21600;', ''),
      );
      final recurring = index([ongoing]);
      expect(
        recurring.window(date('2024-07-01Z'), date('2024-07-03Z')).truncated,
        isTrue,
      );
      expect(
        recurring
            .search(result.events.first.title, date('2024-07-01Z'))
            .single
            .start
            .toUtc(),
        date('2024-07-01Z'),
      );
    },
  );

  test('split UTF-8 survives round trips and unrelated changes', () {
    final input = fixture('split-utf8-octets');
    final document = input.parse();
    final root = document.calendars.single;
    final event = root.components('VEVENT').single;
    expect(event.property('SUMMARY')!.text, 'Café');
    expect(encodeIcalendar(document.serialize()), input.bytes);
    final updated = root.replacing(event, event.setting('LOCATION', 'Here'));
    expect(
      encodeIcalendar(document.replacing(root, updated).serialize()),
      containsAllInOrder(input.bytes),
    );
  });

  final edits = [
    ('following-delete-earlier-rdate', 5, 0, 0, true),
    ('following-rename-earlier-rdate', 5, 0, 0, false),
    ('following-edit-period-duration', 9, 0, 60, false),
    ('following-move-attached-start', 6, 60, 60, false),
    ('following-move-weekdays', 7, 7200, 7200, false),
    ('all-move-exdate-away', 5, 2880, 2880, false),
  ];
  for (final (name, day, startDelta, endDelta, remove) in edits) {
    test(name, () {
      final resource = fixture(
        name.contains('rename') ? 'following-delete-earlier-rdate' : name,
      );
      final original = index([resource]);
      final event = original
          .between(DateTime.utc(2026, 1, day), DateTime.utc(2026, 1, day + 1))
          .first;
      final before = EventDraft.forEvent(event, tz.UTC);
      final after = EventDraft(
        calendar: before.calendar,
        title: name.contains('rename') ? 'Edited' : before.title,
        times: EventTimes(
          before.times.start.add(Duration(minutes: startDelta)),
          before.times.end.add(Duration(minutes: endDelta)),
          allDay: false,
          utc: true,
        ),
        rule: before.rule,
        location: before.location,
        notes: before.notes,
        alarms: before.alarms,
      );
      final result = EventResource(resource, event.source!, tz.UTC).mutate(
        remove ? null : EventPatch(before, after),
        name.startsWith('all-') ? EditScope.all : EditScope.following,
        DateTime.utc(2026),
        newUid: 'qa-split',
      );
      final changed = index([
        for (final raw in [result.original, result.next].nonNulls)
          CalendarResource(
            calendar: calendar.href,
            href: calendar.href.resolve('${raw.length}.ics'),
            etag: '"updated"',
            raw: raw,
          ),
      ]).between(DateTime.utc(2026), DateTime.utc(2026, 2));
      switch (name) {
        case 'following-delete-earlier-rdate' ||
            'following-rename-earlier-rdate':
          expect(changed.first.start.day, 4);
          expect(changed.first.title, 'Master');
          expect(changed.first.source!.uid, event.source!.uid);
          expect(result.original, contains('RDATE:20260104T090000Z'));
          if (remove) expect(changed, hasLength(1));
        case 'following-edit-period-duration':
          expect(changed.last.end.toUtc(), DateTime.utc(2026, 1, 9, 13));
        case 'following-move-attached-start':
          expect(
            changed.singleWhere((item) => item.start.day == 7).start.hour,
            10,
          );
        case 'following-move-weekdays':
          expect(changed.map((item) => item.start.day), [5, 12, 17, 19, 24]);
        case 'all-move-exdate-away':
          expect(changed.map((item) => item.start.day), [7, 14, 16, 21]);
      }
    });
  }
}
