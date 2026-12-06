import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/core/reminder_history.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/ical_fixtures.dart';
import 'support/medication.dart';

final _calendar = CalendarInfo(
  href: Uri.parse('https://fixture.invalid/reminders/'),
  name: 'Reminders',
);

CalendarSnapshot _snapshot(List<String> lines, {CalendarInfo? calendar}) {
  final info = calendar ?? _calendar;
  return CalendarSnapshot(
    [info],
    [
      CalendarResource(
        calendar: info.href,
        href: info.href.resolve('events.ics'),
        etag: '"fixture"',
        raw: vcalendar(lines),
      ),
    ],
  );
}

List<String> _alarm(
  String trigger, {
  String action = 'DISPLAY',
  String parameters = '',
  List<String> extra = const [],
}) => [
  'BEGIN:VALARM',
  'ACTION:$action',
  'TRIGGER$parameters:$trigger',
  ...extra,
  'END:VALARM',
];

List<Reminder> _schedule(
  List<String> lines, {
  tz.Location? zone,
  DateTime? from,
  DateTime? until,
  Set<String> addresses = const {},
  CalendarInfo? calendar,
}) => scheduleReminders(
  _snapshot(lines, calendar: calendar),
  zone ?? tz.UTC,
  from: from ?? DateTime.utc(2026, 12, 3),
  until: until ?? DateTime.utc(2026, 12, 4),
  addresses: addresses,
);

List<DateTime> _triggers(List<Reminder> reminders) => [
  for (final reminder in reminders) reminder.trigger,
];

void _expectText(
  ({String title, List<String> lines}) actual,
  ({String title, List<String> lines}) expected,
) {
  expect(actual.title, expected.title);
  expect(actual.lines, expected.lines);
}

Reminder _reminder(
  DateTime start, {
  String title = 'Porada',
  bool allDay = false,
  EventKind kind = EventKind.event,
  int? birthYear,
}) => Reminder(
  event: CalendarEvent(
    calendar: _calendar,
    start: start,
    end: start.add(Duration(hours: allDay ? 24 : 1)),
    allDay: allDay,
    title: title,
    kind: kind,
    birthYear: birthYear,
  ),
  trigger: start,
  alarmIdentity: 'fixture',
);

void main() {
  late tz.Location prague;
  setUpAll(() {
    zones.initializeTimeZones();
    prague = tz.getLocation('Europe/Prague');
  });

  test('a dense repeated alarm cannot exhaust the budget for other events', () {
    final reminders = _schedule(
      [
        ...vevent('dense-repeats', [
          'SUMMARY:Dense',
          'DTSTART:20261202T000000Z',
          'RRULE:FREQ=MINUTELY;COUNT=4380',
          ..._alarm('PT0S', extra: ['REPEAT:999', 'DURATION:PT1S']),
        ]),
        ...vevent('other-series', [
          'SUMMARY:Ordinary',
          'DTSTART:20261203T100000Z',
          ..._alarm('PT0S'),
        ]),
      ],
      from: DateTime.utc(2026, 12, 2),
      until: DateTime.utc(2026, 12, 5, 1),
    );
    expect(
      reminders.where((entry) => entry.event.title == 'Dense'),
      hasLength(10000),
    );
    expect(
      reminders.singleWhere((entry) => entry.event.title == 'Ordinary').trigger,
      DateTime.utc(2026, 12, 3, 10),
    );
  });

  test('the key keeps the format that stored marks were written with', () {
    final reminder = _schedule(
      vevent('stored', [
        'DTSTART:20261203T100000Z',
        ..._alarm('-PT10M', extra: ['UID:ring']),
      ]),
      until: DateTime.utc(2026, 12, 4),
    ).single;
    expect(
      reminder.key,
      '["https://fixture.invalid/reminders/",'
      '"https://fixture.invalid/reminders/events.ics","stored",'
      '"2026-12-03T10:00:00.000Z","uid:ring","2026-12-03T09:50:00.000Z"]',
    );
  });

  test('a dense ordinary series keeps its current trigger in the window', () {
    final now = DateTime.utc(2026, 12, 4, 12);
    final reminders = _schedule(
      vevent('dense-ordinary', [
        'SUMMARY:Dense',
        'DTSTART:20261201T000000Z',
        'RRULE:FREQ=MINUTELY',
        ..._alarm('PT0S', extra: ['REPEAT:4', 'DURATION:PT10S']),
      ]),
      from: reminderSearchStart(now, {}),
      until: now.add(const Duration(minutes: 1)),
    );
    expect(
      reminders.any((entry) => entry.trigger.isAtSameMomentAs(now)),
      isTrue,
    );
  });

  test('signed durations, both actions and half-open trigger boundaries', () {
    final reminders = _schedule(
      vevent('signed', [
        'DTSTART:20261203T100000Z',
        ..._alarm('-PT15M'),
        ..._alarm('+PT5M', action: 'AUDIO'),
        ..._alarm('PT20M'),
        ..._alarm('PT0S'),
        ..._alarm('-P1W'),
        ..._alarm('-P1DT2H30M'),
      ]),
      from: DateTime.utc(2026, 11, 26, 10),
      until: DateTime.utc(2026, 12, 3, 10, 20),
    );
    expect(_triggers(reminders), [
      DateTime.utc(2026, 11, 26, 10),
      DateTime.utc(2026, 12, 2, 7, 30),
      DateTime.utc(2026, 12, 3, 9, 45),
      DateTime.utc(2026, 12, 3, 10),
      DateTime.utc(2026, 12, 3, 10, 5),
    ]);
  });

  test('RELATED=END uses occurrence duration and exact elapsed offsets', () {
    final reminders = _schedule(
      vevent('end', [
        'DTSTART;TZID=Europe/Prague:20260329T090000',
        'DURATION:PT2H',
        ..._alarm('-P1D'),
        ..._alarm('-PT30M', parameters: ';RELATED=END'),
        ..._alarm('PT15M', parameters: ';RELATED=END'),
      ]),
      zone: prague,
      from: DateTime.utc(2026, 3, 28),
      until: DateTime.utc(2026, 3, 30),
    );
    expect(_triggers(reminders), [
      DateTime.utc(2026, 3, 28, 7),
      DateTime.utc(2026, 3, 29, 8, 30),
      DateTime.utc(2026, 3, 29, 9, 15),
    ]);
  });

  test('an end trigger at midnight includes the event that just ended', () {
    expect(
      _triggers(
        _schedule(
          vevent('end-midnight', [
            'DTSTART:20261202T230000Z',
            'DTEND:20261203T000000Z',
            ..._alarm('PT0S', parameters: ';RELATED=END'),
          ]),
        ),
      ),
      [DateTime.utc(2026, 12, 3)],
    );
  });

  test('absolute triggers fire once without expanding a distant series', () {
    final reminders = _schedule(
      vevent('absolute', [
        'DTSTART:20400101T100000Z',
        'RRULE:FREQ=SECONDLY',
        ..._alarm('20261203T120000Z', parameters: ';VALUE=DATE-TIME'),
      ]),
    );
    expect(_triggers(reminders), [DateTime.utc(2026, 12, 3, 12)]);
    expect(reminders.single.event.start, DateTime.utc(2040, 1, 1, 10));
  });

  test('absolute and relative REPEAT include the initial firing', () {
    final reminders = _schedule(
      vevent('repeat', [
        'DTSTART:20261203T100000Z',
        ..._alarm('-PT10M', extra: ['REPEAT:2', 'DURATION:PT5M']),
        ..._alarm(
          '20261203T120000Z',
          parameters: ';VALUE=DATE-TIME',
          extra: ['REPEAT:2', 'DURATION:PT5M'],
        ),
      ]),
    );
    expect(_triggers(reminders), [
      DateTime.utc(2026, 12, 3, 9, 50),
      DateTime.utc(2026, 12, 3, 9, 55),
      DateTime.utc(2026, 12, 3, 10),
      DateTime.utc(2026, 12, 3, 12),
      DateTime.utc(2026, 12, 3, 12, 5),
      DateTime.utc(2026, 12, 3, 12, 10),
    ]);
    expect(reminders.map((item) => item.key).toSet(), hasLength(6));
  });

  test(
    'absolute alarms on overrides inherit duration and respect cancellations',
    () {
      final reminders = _schedule([
        ...vevent('absolute-override', [
          'DTSTART:20261201T100000Z',
          'DURATION:PT2H',
          'RRULE:FREQ=DAILY',
        ]),
        ...vevent('absolute-override', [
          'RECURRENCE-ID:20261203T100000Z',
          'DTSTART:20261203T140000Z',
          ..._alarm('20261203T140000Z', parameters: ';VALUE=DATE-TIME'),
        ]),
        ...vevent('cancelled-range', [
          'DTSTART:20261201T100000Z',
          'RRULE:FREQ=DAILY',
        ]),
        ...vevent('cancelled-range', [
          'RECURRENCE-ID;RANGE=THISANDFUTURE:20261202T100000Z',
          'STATUS:CANCELLED',
        ]),
        ...vevent('cancelled-range', [
          'RECURRENCE-ID:20261203T100000Z',
          'DTSTART:20261203T100000Z',
          ..._alarm('20261203T100000Z', parameters: ';VALUE=DATE-TIME'),
        ]),
      ]);
      expect(_triggers(reminders), [DateTime.utc(2026, 12, 3, 14)]);
      expect(reminders.single.eventEnd(tz.UTC), DateTime.utc(2026, 12, 3, 16));
    },
  );

  test(
    'a removed absolute alarm on the first occurrence is not resurrected',
    () {
      final reminders = _schedule([
        ...vevent('removed', [
          'DTSTART:20261203T100000Z',
          'RRULE:FREQ=DAILY',
          ..._alarm('20261203T100000Z', parameters: ';VALUE=DATE-TIME'),
        ]),
        ...vevent('removed', [
          'RECURRENCE-ID:20261203T100000Z',
          'DTSTART:20261203T100000Z',
        ]),
      ]);
      expect(reminders, isEmpty);
    },
  );

  test('REPEAT is capped at 1000 total firings for huge counts', () {
    for (final repeat in ['2000', '99999999999999999999999999999999']) {
      final reminders = _schedule(
        vevent('repeat-cap', [
          'DTSTART:20261203T100000Z',
          ..._alarm('PT0S', extra: ['REPEAT:$repeat', 'DURATION:PT1S']),
        ]),
      );
      expect(reminders, hasLength(1000));
      expect(reminders.last.trigger, DateTime.utc(2026, 12, 3, 10, 16, 39));
    }
  });

  test('invalid repetition leaves the initial trigger intact', () {
    for (final extra in [
      ['REPEAT:2'],
      ['DURATION:PT5M'],
      ['REPEAT:-1', 'DURATION:PT5M'],
      ['REPEAT:2', 'DURATION:PT0S'],
      ['REPEAT:2', 'DURATION:-PT1M'],
      ['REPEAT:invalid', 'DURATION:PT1M'],
    ]) {
      final reminders = _schedule(
        vevent('invalid-repeat', [
          'DTSTART:20261203T100000Z',
          ..._alarm('PT0S', extra: extra),
        ]),
      );
      expect(_triggers(reminders), [DateTime.utc(2026, 12, 3, 10)]);
    }
  });

  test('ignores malformed and unsupported alarms without overflow', () {
    final reminders = _schedule(
      vevent('invalid', [
        'DTSTART:20261203T100000Z',
        ..._alarm('PT0S', action: 'EMAIL'),
        ..._alarm('PT0S', action: 'PROCEDURE'),
        ..._alarm('PT0S', parameters: ';RELATED=INVALID'),
        ..._alarm('20261203', parameters: ';VALUE=DATE'),
        ..._alarm('20261203T100000', parameters: ';VALUE=DATE-TIME'),
        ..._alarm('20261303T100000Z', parameters: ';VALUE=DATE-TIME'),
        for (final value in [
          'P',
          'PT',
          'P1DT',
          '--PT1H',
          'P1M',
          '-P999999999999999999999999999W',
          'PT9999999999999999999999999999999999H',
          '-P3661D',
        ])
          ..._alarm(value),
        ..._alarm('PT0S'),
      ]),
    );
    expect(_triggers(reminders), [DateTime.utc(2026, 12, 3, 10)]);
  });

  for (final (zoneName, dates) in [
    ('Europe/Prague', [DateTime.utc(2026, 3, 29), DateTime.utc(2026, 10, 25)]),
    ('Pacific/Auckland', [DateTime.utc(2026, 4, 5), DateTime.utc(2026, 9, 27)]),
    ('Asia/Tokyo', [DateTime.utc(2026, 3, 29), DateTime.utc(2026, 10, 25)]),
  ]) {
    test('all-day 09:00 uses local dates across DST in $zoneName', () {
      final zone = tz.getLocation(zoneName);
      for (final date in dates) {
        final next = shiftDays(date, 1);
        final expected = tz.TZDateTime(
          zone,
          date.year,
          date.month,
          date.day,
          9,
        );
        final reminders = _schedule(
          [
            ...vevent('same-day', [
              'DTSTART;VALUE=DATE:${icalDateValue(date, allDay: true)}',
              ..._alarm('PT9H'),
            ]),
            ...vevent('previous-day', [
              'DTSTART;VALUE=DATE:${icalDateValue(next, allDay: true)}',
              ..._alarm('-PT15H'),
            ]),
            ...vevent('end', [
              'DTSTART;VALUE=DATE:${icalDateValue(date, allDay: true)}',
              'DTEND;VALUE=DATE:${icalDateValue(next, allDay: true)}',
              ..._alarm('-PT15H', parameters: ';RELATED=END'),
            ]),
          ],
          zone: zone,
          from: expected,
          until: expected.add(const Duration(seconds: 1)),
        );
        expect(reminders, hasLength(3));
        expect(
          reminders.every((item) => item.trigger.isAtSameMomentAs(expected)),
          isTrue,
        );
      }
    });
  }

  test('all-day repeated durations remain wall-clock durations across DST', () {
    final reminders = _schedule(
      vevent('wall-repeat', [
        'DTSTART;VALUE=DATE:20260328',
        ..._alarm('PT9H', extra: ['REPEAT:2', 'DURATION:PT24H']),
      ]),
      zone: prague,
      from: DateTime.utc(2026, 3, 28),
      until: DateTime.utc(2026, 3, 31),
    );
    expect(_triggers(reminders), [
      DateTime.utc(2026, 3, 28, 8),
      DateTime.utc(2026, 3, 29, 7),
      DateTime.utc(2026, 3, 30, 7),
    ]);
  });

  test('absolute repeats stay elapsed even for an all-day event', () {
    final reminders = _schedule(
      vevent('absolute-all-day', [
        'DTSTART;VALUE=DATE:20260328',
        ..._alarm(
          '20260328T080000Z',
          parameters: ';VALUE=DATE-TIME',
          extra: ['REPEAT:1', 'DURATION:P1D'],
        ),
      ]),
      zone: prague,
      from: DateTime.utc(2026, 3, 28),
      until: DateTime.utc(2026, 3, 30),
    );
    expect(_triggers(reminders), [
      DateTime.utc(2026, 3, 28, 8),
      DateTime.utc(2026, 3, 29, 8),
    ]);
  });

  test('eventEnd translates exclusive all-day end into the requested zone', () {
    for (final date in [
      DateTime.utc(2026, 3, 29),
      DateTime.utc(2026, 10, 25),
    ]) {
      final reminder = _reminder(date, allDay: true);
      final localStart = tz.TZDateTime(prague, date.year, date.month, date.day);
      expect(
        reminder
            .eventEnd(prague)
            .isAtSameMomentAs(
              tz.TZDateTime(prague, date.year, date.month, date.day + 1),
            ),
        isTrue,
      );
      expect(
        reminder.eventEnd(prague).difference(localStart).inHours,
        date.month == 3 ? 23 : 25,
      );
    }
    final timed = _reminder(DateTime.utc(2026, 12, 3, 10));
    expect(timed.eventEnd(prague), DateTime.utc(2026, 12, 3, 11));
  });

  test('changing zones rebuilds all-day and floating alarms', () {
    final lines = [
      ...vevent('date', ['DTSTART;VALUE=DATE:20261203', ..._alarm('PT9H')]),
      ...vevent('floating', ['DTSTART:20261203T090000', ..._alarm('PT0S')]),
    ];
    expect(
      _triggers(_schedule(lines, zone: prague)),
      List.filled(2, DateTime.utc(2026, 12, 3, 8)),
    );
    expect(
      _triggers(_schedule(lines, zone: tz.getLocation('Asia/Tokyo'))),
      List.filled(2, DateTime.utc(2026, 12, 3)),
    );
  });

  test('each series uses its own shifted window', () {
    final reminders = _schedule([
      ...vevent('future', ['DTSTART:20261210T100000Z', ..._alarm('-P1W')]),
      ...vevent('past', ['DTSTART:20261202T100000Z', ..._alarm('P1D')]),
      ...vevent('today', ['DTSTART:20261203T100000Z', ..._alarm('PT0S')]),
    ]);
    expect(reminders.map((item) => item.event.source!.uid).toSet(), {
      'future',
      'past',
      'today',
    });
    expect(_triggers(reminders), List.filled(3, DateTime.utc(2026, 12, 3, 10)));
  });

  test('far-reaching and dense alarms cannot crowd out another series', () {
    final reminders = _schedule([
      ...vevent('dense', [
        'DTSTART:20000101T000000Z',
        'RRULE:FREQ=MINUTELY',
        ..._alarm('-P3660D'),
        ..._alarm('PT0S'),
      ]),
      ...vevent('pathological', [
        'DTSTART:20000101T000000Z',
        'RRULE:FREQ=SECONDLY',
        ..._alarm('-P1000000000D'),
      ]),
      ...vevent('today', ['DTSTART:20261203T120000Z', ..._alarm('PT0S')]),
    ]);
    expect(
      reminders
          .where((item) => item.event.source!.uid == 'today')
          .single
          .trigger,
      DateTime.utc(2026, 12, 3, 12),
    );
    expect(
      reminders.where(
        (item) =>
            item.event.source!.uid == 'dense' &&
            item.event.start.isAtSameMomentAs(DateTime.utc(2026, 12, 3, 12)),
      ),
      isNotEmpty,
    );
  });

  test('hidden calendars participate but unavailable calendars do not', () {
    final lines = vevent('hidden', [
      'DTSTART:20261203T120000Z',
      ..._alarm('PT0S'),
    ]);
    expect(
      _schedule(
        lines,
        calendar: CalendarInfo(
          href: _calendar.href,
          name: 'Hidden',
          visible: false,
        ),
      ),
      hasLength(1),
    );
    expect(
      _schedule(
        lines,
        calendar: CalendarInfo(
          href: _calendar.href,
          name: 'Unavailable',
          available: false,
        ),
      ),
      isEmpty,
    );
  });

  test('cancelled events stay silent even if retained for display', () {
    expect(
      _schedule([
        for (final keep in [false, true])
          ...vevent('cancelled-$keep', [
            'DTSTART:20261203T120000Z',
            'STATUS:CANCELLED',
            if (keep) 'X-EASYCALENDAR-KEEP-CANCELLED:TRUE',
            ..._alarm('PT0S'),
          ]),
      ]),
      isEmpty,
    );
  });

  test('offline addresses recognize declined invitations and aliases', () {
    final lines = [
      ...vevent('declined', [
        'DTSTART:20261203T120000Z',
        'ATTENDEE;PARTSTAT=DECLINED:mailto:ALIAS%40example.invalid',
        ..._alarm('PT0S'),
      ]),
      ...vevent('accepted', [
        'DTSTART:20261203T120000Z',
        'ATTENDEE;PARTSTAT=ACCEPTED:mailto:alias@example.invalid',
        'ATTENDEE;PARTSTAT=DECLINED:mailto:someone@example.invalid',
        ..._alarm('PT0S'),
      ]),
    ];
    expect(
      _schedule(
        lines,
        addresses: {'MAILTO:alias@example.invalid'},
      ).map((item) => item.event.source!.uid),
      ['accepted'],
    );
    expect(_schedule(lines), hasLength(2));
  });

  test('overrides inherit participation unless they specify their own', () {
    final reminders = _schedule(
      [
        ...vevent('invite', [
          'DTSTART:20261201T120000Z',
          'RRULE:FREQ=DAILY;COUNT=4',
          'ATTENDEE;PARTSTAT=DECLINED:mailto:me@example.invalid',
          ..._alarm('PT0S'),
        ]),
        ...vevent('invite', [
          'RECURRENCE-ID:20261203T120000Z',
          'DTSTART:20261203T130000Z',
          ..._alarm('PT0S'),
        ]),
        ...vevent('invite', [
          'RECURRENCE-ID:20261204T120000Z',
          'DTSTART:20261204T130000Z',
          'ATTENDEE;PARTSTAT=ACCEPTED:mailto:me@example.invalid',
          ..._alarm('PT0S'),
        ]),
      ],
      addresses: {'ME@example.invalid'},
      from: DateTime.utc(2026, 12, 1),
      until: DateTime.utc(2026, 12, 5),
    );
    expect(_triggers(reminders), [DateTime.utc(2026, 12, 4, 13)]);
  });

  test(
    'moved, excluded, cancelled and alarm-free overrides keep their semantics',
    () {
      final reminders = _schedule(
        [
          ...vevent('series', [
            'DTSTART:20261201T100000Z',
            'RRULE:FREQ=DAILY;COUNT=6',
            'EXDATE:20261202T100000Z',
            ..._alarm('PT0S'),
          ]),
          ...vevent('series', [
            'RECURRENCE-ID:20261203T100000Z',
            'DTSTART:20261220T140000Z',
            ..._alarm('-PT15M'),
          ]),
          ...vevent('series', [
            'RECURRENCE-ID:20261204T100000Z',
            'DTSTART:20261204T100000Z',
          ]),
          ...vevent('series', [
            'RECURRENCE-ID:20261205T100000Z',
            'STATUS:CANCELLED',
            ..._alarm('PT0S'),
          ]),
        ],
        from: DateTime.utc(2026, 12, 1),
        until: DateTime.utc(2026, 12, 21),
      );
      expect(_triggers(reminders), [
        DateTime.utc(2026, 12, 1, 10),
        DateTime.utc(2026, 12, 6, 10),
        DateTime.utc(2026, 12, 20, 13, 45),
      ]);
      expect(
        reminders.last.event.source!.anchor,
        DateTime.utc(2026, 12, 3, 10),
      );
    },
  );

  test('THISANDFUTURE alarms follow moved occurrences and keep anchors', () {
    final reminders = _schedule(
      [
        ...vevent('range', [
          'DTSTART:20261201T100000Z',
          'RRULE:FREQ=DAILY;COUNT=4',
          ..._alarm('-PT15M'),
        ]),
        ...vevent('range', [
          'RECURRENCE-ID;RANGE=THISANDFUTURE:20261202T100000Z',
          'DTSTART:20261202T140000Z',
          ..._alarm('-PT30M'),
        ]),
      ],
      from: DateTime.utc(2026, 12, 1),
      until: DateTime.utc(2026, 12, 5),
    );
    expect(_triggers(reminders), [
      DateTime.utc(2026, 12, 1, 9, 45),
      for (var day = 2; day <= 4; day++) DateTime.utc(2026, 12, day, 13, 30),
    ]);
    expect(reminders.last.event.source!.anchor, DateTime.utc(2026, 12, 4, 10));
  });

  test('RDATE periods supply their own end for RELATED=END', () {
    final reminders = _schedule(
      vevent('period', [
        'DTSTART:20261201T100000Z',
        'DURATION:PT1H',
        'RDATE;VALUE=PERIOD:20261203T100000Z/PT3H',
        ..._alarm('-PT15M', parameters: ';RELATED=END'),
      ]),
    );
    expect(_triggers(reminders), [DateTime.utc(2026, 12, 3, 12, 45)]);
  });

  test(
    'taken doses are skipped, a recurring master mark does not mark its future',
    () {
      final resource = medicationResources(
        medicationChange(isoprinosin(callLead: null)),
      ).first;
      final master = resource
          .parse()
          .calendars
          .single
          .components('VEVENT')
          .single;
      final uid = master.property('UID')!.rawValue;
      final lines = [
        ...master.serialize().trim().split('\r\n'),
        ...vevent(uid, [
          'RECURRENCE-ID;TZID=Europe/Prague:20261203T190000',
          'DTSTART;TZID=Europe/Prague:20261203T190000',
          '$medicationTakenProperty:20261203T180000Z',
          ..._alarm('PT0S'),
        ]),
      ];
      final reminders = _schedule(
        lines,
        zone: prague,
        from: DateTime.utc(2026, 12, 2),
        until: DateTime.utc(2026, 12, 5),
      );
      expect(reminders, hasLength(2));
      expect(reminders.every((item) => item.isDose), isTrue);
      expect(
        reminders.any((item) => item.trigger == DateTime.utc(2026, 12, 3, 18)),
        isFalse,
      );
      final masterMarked = master.setting(
        medicationTakenProperty,
        '20261202T180000Z',
      );
      expect(
        _schedule(
          masterMarked.serialize().trim().split('\r\n'),
          zone: prague,
        ).single.isDose,
        isTrue,
      );
    },
  );

  test(
    'state keys survive metadata, alarm reordering and representation changes',
    () {
      List<Reminder> make({bool changed = false}) => _schedule(
        vevent('key', [
          'DTSTART:20261203T100000Z',
          'SUMMARY:${changed ? 'New title' : 'Old title'}',
          'DESCRIPTION:${changed ? 'New notes' : 'Old notes'}',
          if (changed) ..._alarm('-PT30M', action: 'AUDIO'),
          ..._alarm(
            changed ? '-PT900S' : '-PT15M',
            extra: ['DESCRIPTION:${changed ? 'New title' : 'Old title'}'],
          ),
          if (!changed) ..._alarm('-PT30M', action: 'AUDIO'),
        ]),
      );
      expect(
        make().map((item) => item.key),
        make(changed: true).map((item) => item.key),
      );
      final baseline = make().last;
      expect(
        Reminder(
          event: baseline.event,
          trigger: baseline.trigger.add(const Duration(seconds: 1)),
          alarmIdentity: baseline.alarmIdentity,
        ).key,
        isNot(baseline.key),
      );
      expect(
        Reminder(
          event: baseline.event,
          trigger: baseline.trigger,
          alarmIdentity: 'different',
        ).key,
        isNot(baseline.key),
      );
      final event = baseline.event;
      final source = event.source!;
      for (final (calendar, resource, anchor) in [
        (
          CalendarInfo(
            href: Uri.parse('https://fixture.invalid/other/'),
            name: 'Other',
          ),
          source.resource,
          source.anchor,
        ),
        (
          event.calendar,
          CalendarResource(
            calendar: source.resource.calendar,
            href: source.resource.href.resolve('other.ics'),
            etag: '"fixture"',
            raw: source.resource.raw,
          ),
          source.anchor,
        ),
        (
          event.calendar,
          source.resource,
          source.anchor.add(const Duration(days: 1)),
        ),
      ]) {
        final replacement = CalendarEvent(
          calendar: calendar,
          start: event.start,
          end: event.end,
          allDay: false,
          title: event.title,
          source: EventSource(
            resource,
            source.master,
            source.component,
            anchor,
          ),
        );
        expect(
          Reminder(
            event: replacement,
            trigger: baseline.trigger,
            alarmIdentity: baseline.alarmIdentity,
          ).key,
          isNot(baseline.key),
        );
      }
    },
  );

  test(
    'UID identifies an alarm across edits and repeated calls are deterministic',
    () {
      final lines = vevent('uid', [
        'DTSTART:20261203T100000Z',
        ..._alarm('-PT15M', extra: ['UID:alarm-one']),
      ]);
      expect(_schedule(lines).single.alarmIdentity, 'uid:alarm-one');
      expect(_schedule(lines).single.key, _schedule(lines).single.key);
      expect(
        _schedule(
          lines,
          from: DateTime.utc(2026, 12, 4),
          until: DateTime.utc(2026, 12, 3),
        ),
        isEmpty,
      );
    },
  );

  group('personal text', () {
    ({String title, List<String> lines}) describe(
      Reminder reminder,
      DateTime now,
      String language, {
      tz.Location? zone,
    }) => reminderText(
      reminder,
      now: now,
      zone: zone ?? prague,
      language: language,
    );

    test('ordinary upcoming, current and missed text in both languages', () {
      final event = _reminder(DateTime.utc(2026, 12, 3, 10));
      for (final (minutes, cs, en) in [
        (-15, 'Za 15 minut: Porada', 'In 15 minutes: Porada'),
        (-2, 'Za 2 minuty: Porada', 'In 2 minutes: Porada'),
        (-1, 'Za minutu: Porada', 'In 1 minute: Porada'),
        (0, 'Teď: Porada', 'Now: Porada'),
        (1, 'Před minutou: Porada', '1 minute ago: Porada'),
        (2, 'Před 2 minutami: Porada', '2 minutes ago: Porada'),
        (120, 'Před 2 h: Porada', '2 h ago: Porada'),
      ]) {
        final now = event.event.start.add(Duration(minutes: minutes));
        expect(describe(event, now, 'cs').title, cs);
        expect(describe(event, now, 'en').title, en);
      }
      expect(
        describe(
          event,
          event.event.start.add(const Duration(seconds: 15)),
          'cs',
        ).title,
        'Teď: Porada',
      );
    });

    test(
      'birthday age, today, tomorrow and weekday dates in both languages',
      () {
        final birthday = _reminder(
          DateTime.utc(2026, 12, 12),
          title: 'Petr',
          allDay: true,
          kind: EventKind.birthday,
          birthYear: 1986,
        );
        for (final (day, cs, en) in [
          (12, 'Petr má dnes 40. narozeniny.', 'Petr turns 40 today.'),
          (11, 'Petr má zítra 40. narozeniny.', 'Petr turns 40 tomorrow.'),
          (
            7,
            'Petr má v sobotu 12. 12. 40. narozeniny.',
            'Petr turns 40 on Saturday 12 December.',
          ),
        ]) {
          final now = DateTime.utc(2026, 12, day, 10);
          _expectText(describe(birthday, now, 'cs'), (
            title: 'Petr',
            lines: [cs, 'Nezapomeňte popřát.'],
          ));
          _expectText(describe(birthday, now, 'en'), (
            title: 'Petr',
            lines: [en, 'Don’t forget to send your wishes.'],
          ));
        }
      },
    );

    test('birthdays without a usable birth year and missed birthdays', () {
      for (final year in [null, 2026, 2027]) {
        final birthday = _reminder(
          DateTime.utc(2026, 12, 12),
          title: 'Alex',
          allDay: true,
          kind: EventKind.birthday,
          birthYear: year,
        );
        expect(
          describe(birthday, DateTime.utc(2026, 12, 12, 10), 'cs').lines.first,
          'Alex má dnes narozeniny.',
        );
        expect(
          describe(birthday, DateTime.utc(2026, 12, 12, 10), 'en').lines.first,
          'It’s Alex’s birthday today.',
        );
        expect(
          describe(birthday, DateTime.utc(2026, 12, 13, 10), 'cs').lines.first,
          'Alex: narozeniny včera.',
        );
        expect(
          describe(birthday, DateTime.utc(2026, 12, 13, 10), 'en').lines.first,
          'It was Alex’s birthday yesterday.',
        );
      }
    });

    test('dates use the local day and occurrence year, including leap-day birthdays', () {
      final birthday = _reminder(
        DateTime.utc(2027, 1, 1),
        title: 'Alex',
        allDay: true,
        kind: EventKind.birthday,
        birthYear: 1987,
      );
      expect(
        describe(
          birthday,
          DateTime.utc(2026, 12, 31, 23, 30),
          'cs-CZ',
        ).lines.first,
        'Alex má dnes 40. narozeniny.',
      );
      expect(
        describe(birthday, DateTime.utc(2026, 12, 30, 12), 'cs').lines.first,
        'Alex má v pátek 1. 1. 2027 40. narozeniny.',
      );
      expect(
        describe(birthday, DateTime.utc(2026, 12, 1), 'en').lines.first,
        'Alex turns 40 on 1 January 2027.',
      );
      final leap = _reminder(
        DateTime.utc(2028, 2, 29),
        title: 'Alex',
        allDay: true,
        kind: EventKind.birthday,
        birthYear: 1988,
      );
      expect(
        describe(leap, DateTime.utc(2028, 2, 29, 10), 'en').lines.first,
        'Alex turns 40 today.',
      );
    });

    test('dose includes the person, local time and unchanged notes', () {
      final resources = medicationResources(
        medicationChange(
          isoprinosin(
            contacts: true,
            callLead: null,
            packs: const [
              MedicationPack(2, 2, [1140], notes: 'S jídlem.'),
            ],
          ),
        ),
      );
      final event = EventIndex(
        CalendarSnapshot([medicationCalendar], resources),
        prague,
      ).between(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 3)).single;
      final reminder = Reminder(
        event: event,
        trigger: event.start,
        alarmIdentity: 'dose',
      );
      for (final (language, title, time) in [
        ('cs', 'Čas na lék', 'dnes 19:00'),
        ('en', 'Time for medicine', 'today 19:00'),
      ]) {
        final text = describe(reminder, event.start, language);
        expect(text.title, title);
        expect(text.lines.take(2), ['Isoprinosin 2 tbl (Anička)', time]);
        expect(text.lines.last, 'S jídlem.');
      }
    });

    test(
      'call uses plan contacts and converts the last dose from the plan zone',
      () {
        final plan = isoprinosin(contacts: true);
        final state = MedicationState(
          'call',
          1,
          plan,
          DateTime.utc(2026, 12, 27, 12),
          DateTime.utc(2026, 12, 22, 8),
        );
        final reminder = _schedule(
          vevent('call', [
            'DTSTART:20261222T070000Z',
            'SUMMARY:Stored call title',
            'CATEGORIES:Medication',
            '$medicationIdProperty:call',
            '$medicationDoseProperty:call',
            '$medicationPlanProperty:${state.encode()}',
            ..._alarm('PT0S'),
          ]),
          zone: prague,
          from: DateTime.utc(2026, 12, 22),
          until: DateTime.utc(2026, 12, 23),
        ).single;
        expect(reminder.isDose, isFalse);
        _expectText(describe(reminder, reminder.trigger, 'cs'), (
          title: 'Zavolejte o další balení: Isoprinosin (Anička)',
          lines: [
            'MUDr. Nováková',
            'Telefon 603 123 456',
            'Poslední dávka ne 27. 12. 12:00',
          ],
        ));
        _expectText(describe(reminder, reminder.trigger, 'en'), (
          title: 'Call for the next pack: Isoprinosin (Anička)',
          lines: [
            'MUDr. Nováková',
            'Phone 603 123 456',
            'Last dose Sun 27 Dec 12:00',
          ],
        ));
        expect(
          describe(
            reminder,
            reminder.trigger,
            'en',
            zone: tz.getLocation('Asia/Tokyo'),
          ).lines.last,
          'Last dose Sun 27 Dec 20:00',
        );
      },
    );

    test('call without contacts does not invent contact or dose details', () {
      final state = MedicationState(
        'call',
        1,
        isoprinosin(),
        null,
        DateTime.utc(2026, 12, 3, 10),
      );
      final reminder = _schedule(
        vevent('call-empty', [
          'DTSTART:20261203T100000Z',
          'CATEGORIES:Medication',
          '$medicationIdProperty:call',
          '$medicationDoseProperty:call',
          '$medicationPlanProperty:${state.encode()}',
          ..._alarm('PT0S'),
        ]),
      ).single;
      _expectText(describe(reminder, reminder.trigger, 'cs'), (
        title: 'Zavolejte o další balení: Isoprinosin',
        lines: <String>[],
      ));
      _expectText(describe(reminder, reminder.trigger, 'en'), (
        title: 'Call for the next pack: Isoprinosin',
        lines: <String>[],
      ));
    });
  });
}
