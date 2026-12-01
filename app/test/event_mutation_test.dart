import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/platform/linux_time_zone.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/ical_fixtures.dart';

final _calendar = Uri.parse('http://127.0.0.1:18142/easycalendar/personal/');
final _now = DateTime.utc(2026, 11, 30, 8);
const _localId = 'Europe/Prague';
late tz.Location _local;

CalendarEvent _event(String raw, int day) {
  final index = EventIndex(
    CalendarSnapshot(
      [CalendarInfo(href: _calendar, name: 'Test', readOnly: false)],
      [
        CalendarResource(
          calendar: _calendar,
          href: _calendar.resolve('event.ics'),
          etag: '"1"',
          raw: raw,
        ),
      ],
    ),
    _local,
  );
  return index
      .between(DateTime.utc(2026, 3, day), DateTime.utc(2026, 3, day + 1))
      .single;
}

IcalComponent _root(String raw) => IcalDocument.parse(raw).calendars.single;
IcalComponent _master(String raw) =>
    _root(raw)
        .components('VEVENT')
        .singleWhere((event) => event.property('RECURRENCE-ID') == null);

EventDraft _changes(
  EventDraft before, {
  String? title,
  String? notes,
  Duration shift = Duration.zero,
  List<EventAlarm>? alarms,
}) => EventDraft(
  calendar: before.calendar,
  title: title ?? before.title,
  rule: before.rule,
  times: EventTimes(
    before.times.start.add(shift),
    before.times.end.add(shift),
    allDay: before.times.allDay,
    tzid: before.times.tzid,
    utc: before.times.utc,
  ),
  location: before.location,
  notes: notes ?? before.notes,
  alarms: alarms ?? before.alarms,
);

void main() {
  setUpAll(() {
    zones.initializeTimeZones();
    _local = tz.getLocation(_localId);
  });

  final keepAlarm = [
    'BEGIN:VALARM',
    'ACTION:EMAIL',
    'TRIGGER;VALUE=DATE-TIME:20260324T080000Z',
    'ATTENDEE:mailto:calendar@example.invalid',
    'X-WR-ALARMUID:calendar-reminder',
    'DESCRIPTION:Existing',
    'END:VALARM',
  ];
  final removeAlarm = [
    'BEGIN:VALARM',
    'ACTION:AUDIO',
    'TRIGGER;RELATED=END:-PT15M',
    'X-KASHCAL-ALARM-ID:existing',
    'END:VALARM',
  ];
  final raw = vcalendar([
    'X-WR-CALNAME:Example',
    ...vevent('event', [
      'SUMMARY;LANGUAGE=cs:Porada',
      'DTSTART;TZID=/freeassociation.sourceforge.net/Europe/Prague:20260324T100000',
      'DTEND;TZID=Europe/Prague:20260324T110000',
      'LAST-MODIFIED:20260101T000000Z',
      'X-MOZ-GENERATION:7',
      'ORGANIZER;CN="Team, Lead":mailto:lead@example.invalid',
      'ATTENDEE;PARTSTAT=ACCEPTED;CN=Guest:mailto:guest@example.invalid',
      'X-APPLE-STRUCTURED-LOCATION;X-TITLE="Meeting room":geo:50.1,14.4',
      'DESCRIPTION:Folded text\\nSecond line and',
      ' a continuation',
      ...keepAlarm,
      'X-POSITION-AFTER-ALARM:Keep',
      ...removeAlarm,
    ]),
  ]);

  test(
    'preserves every other byte when editing a title or one existing alarm',
    () {
      final event = _event(raw, 24);
      final source = event.source!;
      final before = EventDraft.forEvent(event, _local);
      final after = _changes(before, title: 'Schůzka, 1; další');
      final writer = EventResource(source.resource, source, _local);
      final edited = writer
          .mutate(EventPatch(before, after), EditScope.all, _now)
          .original!;
      final expected = raw
          .replaceFirst(
            'SUMMARY;LANGUAGE=cs:Porada',
            r'SUMMARY;LANGUAGE=cs:Schůzka\, 1\; další',
          )
          .replaceAll(RegExp('20260101T(?:00|12)0000Z'), '20261130T080000Z');
      expect(edited, expected);

      final alarms = _changes(
        before,
        alarms: [
          before.alarms.first,
          const EventAlarm.before(Duration(minutes: 47)),
        ],
      );
      final result = writer
          .mutate(EventPatch(before, alarms), EditScope.all, _now)
          .original!;
      final added = _master(result).components('VALARM').last;
      expect(added.property('TRIGGER')!.rawValue, '-PT47M');
      expect(
        result.replaceFirst(added.serialize(), ''),
        raw
            .replaceFirst('${removeAlarm.join('\r\n')}\r\n', '')
            .replaceAll(RegExp('20260101T(?:00|12)0000Z'), '20261130T080000Z'),
      );
    },
  );

  test('date-only occurrence writes preserve anchor type and leave neighbors untouched', () {
    final recurring = vcalendar(
      vevent('day', [
        'SUMMARY:Series',
        'DTSTART;VALUE=DATE:20260324',
        'RRULE:FREQ=DAILY;COUNT=9',
        ...keepAlarm,
        'X-LINE-AFTER-ALARM:Keep',
      ]),
    );
    final event = _event(recurring, 26);
    final source = event.source!;
    final before = EventDraft.forEvent(event, _local);
    final writer = EventResource(source.resource, source, _local);
    final edited = writer
        .mutate(
          EventPatch(before, _changes(before, title: 'Only')),
          EditScope.only,
          _now,
        )
        .original!;
    final exception = _root(edited).components('VEVENT').last;
    expect(
      exception.property('RECURRENCE-ID')!.header,
      'RECURRENCE-ID;VALUE=DATE',
    );
    expect(exception.property('RECURRENCE-ID')!.rawValue, '20260326');
    expect(
      exception.components('VALARM').single.serialize(),
      "${keepAlarm.join('\r\n')}\r\n",
    );
    expect(edited.replaceFirst(exception.serialize(), ''), recurring);
    final editedSource = _event(edited, 26).source!;
    final deleted = EventResource(
      editedSource.resource,
      editedSource,
      _local,
    ).mutate(null, EditScope.only, _now).original!;
    expect(_root(deleted).components('VEVENT'), hasLength(1));
    expect(
      _master(deleted).property('EXDATE')!.serialize(),
      'EXDATE;VALUE=DATE:20260326\r\n',
    );
    expect(
      deleted.indexOf('BEGIN:VALARM'),
      lessThan(deleted.indexOf('X-LINE-AFTER-ALARM')),
    );
  });

  test(
    'following split truncates in UTC and moves precise exceptions and alarms',
    () {
      final recurring = vcalendar([
        ...vevent('series', [
          'SUMMARY:Series',
          'DTSTART;TZID=$_localId:20260324T100000',
          'DURATION:PT1H',
          'RRULE:FREQ=DAILY;UNTIL=20260404T080000Z',
          'EXDATE;TZID=$_localId:20260325T100000,20260330T100000',
          ...keepAlarm,
        ]),
        ...vevent('series', [
          'RECURRENCE-ID;TZID=$_localId:20260331T100000',
          'DTSTART;TZID=$_localId:20260331T110000',
          'X-EVOLUTION-ITEM:Retain',
          ...removeAlarm,
        ]),
      ]);
      final event = _event(recurring, 29);
      final source = event.source!;
      final before = EventDraft.forEvent(event, _local);
      final result = EventResource(source.resource, source, _local).mutate(
        EventPatch(before, _changes(before, shift: const Duration(hours: 2))),
        EditScope.following,
        _now,
        newUid: 'next',
      );
      final past = _master(result.original!);
      final future = _master(result.next!);
      expect(
        past.property('RRULE')!.rawValue,
        'FREQ=DAILY;UNTIL=20260329T075959Z',
      );
      expect(
        future.property('RRULE')!.rawValue,
        'FREQ=DAILY;UNTIL=20260404T100000Z',
      );
      expect(past.property('EXDATE')!.rawValue, '20260325T100000');
      expect(future.property('EXDATE')!.rawValue, '20260330T120000');
      final moved = _root(result.next!).components('VEVENT').last;
      expect(moved.property('UID')!.rawValue, 'next');
      expect(moved.property('RECURRENCE-ID')!.rawValue, '20260331T120000');
      expect(moved.property('DTSTART')!.rawValue, '20260331T110000');
      expect(
        moved.components('VALARM').single.serialize(),
        "${removeAlarm.join('\r\n')}\r\n",
      );
      expect(moved.property('X-EVOLUTION-ITEM')!.rawValue, 'Retain');
    },
  );

  test('all-occurrence move shifts EXDATE and recurrence IDs by wall time through DST', () {
    final recurring = vcalendar([
      ...vevent('all', [
        'SUMMARY:Series',
        'DTSTART;TZID=$_localId:20260327T100000',
        'DURATION:PT1H',
        'RRULE:FREQ=DAILY;COUNT=7',
        'EXDATE:20260328T090000Z',
      ]),
      ...vevent('all', [
        'RECURRENCE-ID:20260329T080000Z',
        'DTSTART;TZID=$_localId:20260329T103000',
        'SEQUENCE:4',
        ...removeAlarm,
      ]),
    ]);
    final event = _event(recurring, 27);
    final source = event.source!;
    final before = EventDraft.forEvent(event, _local);
    final result = EventResource(source.resource, source, _local)
        .mutate(
          EventPatch(before, _changes(before, shift: const Duration(days: 1))),
          EditScope.all,
          _now,
        )
        .original!;
    expect(_master(result).property('DTSTART')!.rawValue, '20260328T100000');
    expect(_master(result).property('EXDATE')!.rawValue, '20260329T080000Z');
    final exception = _root(result).components('VEVENT').last;
    expect(exception.property('RECURRENCE-ID')!.rawValue, '20260330T080000Z');
    expect(exception.property('DTSTART')!.rawValue, '20260329T103000');
    expect(
      exception.components('VALARM').single.serialize(),
      "${removeAlarm.join('\r\n')}\r\n",
    );
  });

  test(
    'new timed event declares the IANA zone and uses offsets from Linux tzdata',
    () async {
      final local = await extendLinuxZone(_local);
      final summer = DateTime.utc(2045, 7, 20, 10);
      expect(
        local.timeZone(summer.millisecondsSinceEpoch).offset,
        const Duration(hours: 2),
      );
      final zone = newCalendarEvent(
        EventDraft(
          calendar: _calendar,
          title: 'Meeting',
          times: EventTimes(
            summer,
            summer.add(const Duration(hours: 1)),
            allDay: false,
            tzid: _localId,
          ),
          alarms: [const EventAlarm.before(Duration.zero)],
        ),
        '9ee5bfaa-45d1-49e3-994a-9d0f49bfa665',
        _now,
        local,
      );
      final vtimezone = zone.components('VTIMEZONE').single;
      expect(vtimezone.property('TZID')?.text, _localId);
      expect(
        vtimezone
            .components('DAYLIGHT')
            .where(
              (observance) =>
                  observance.property('TZOFFSETFROM')?.rawValue == '+0100' &&
                  observance.property('TZOFFSETTO')?.rawValue == '+0200',
            ),
        isNotEmpty,
      );
      expect(vtimezone.serialize(), contains('20450326T020000'));
      final component = zone.components('VEVENT').single;
      expect(component.property('DTSTART')?.parameter('TZID'), _localId);
      expect(component.property('CREATED')?.rawValue, '20261130T080000Z');
      expect(
        component.components('VALARM').single.property('TRIGGER')!.rawValue,
        'PT0S',
      );
    },
  );

  test('moving a whole series later keeps the occurrence at its UNTIL', () {
    final series = vcalendar([
      ...vevent('until', [
        'SUMMARY:Series',
        'DTSTART;TZID=$_localId:20260310T090000',
        'DTEND;TZID=$_localId:20260310T100000',
        'RRULE:FREQ=DAILY;UNTIL=20260314T080000Z',
      ]),
    ]);
    final event = _event(series, 10);
    final source = event.source!;
    final before = EventDraft.forEvent(event, _local);
    final result = EventResource(source.resource, source, _local)
        .mutate(
          EventPatch(before, _changes(before, shift: const Duration(hours: 1))),
          EditScope.all,
          _now,
        )
        .original!;
    expect(
      _master(result).property('RRULE')!.rawValue,
      'FREQ=DAILY;UNTIL=20260314T090000Z',
    );
    for (var day = 10; day <= 14; day++) {
      expect(_event(result, day).start.hour, 10);
    }
  });

  test('editing notes drops the stale HTML copies of the old text', () {
    final html = vcalendar([
      ...vevent('html', [
        'SUMMARY:Notes',
        'DTSTART;TZID=$_localId:20260310T090000',
        'DTEND;TZID=$_localId:20260310T100000',
        'DESCRIPTION;LANGUAGE=cs;ALTREP="data:text/html,%3Cp%3EOld%3C%2Fp%3E":Old',
        'X-ALT-DESC;FMTTYPE=text/html:<p>Old</p>',
        'X-MOZ-GENERATION:3',
      ]),
    ]);
    final event = _event(html, 10);
    final source = event.source!;
    final before = EventDraft.forEvent(event, _local);
    final result = EventResource(source.resource, source, _local)
        .mutate(
          EventPatch(before, _changes(before, notes: 'New')),
          EditScope.all,
          _now,
        )
        .original!;
    final master = _master(result);
    expect(master.property('DESCRIPTION')!.header, 'DESCRIPTION;LANGUAGE=cs');
    expect(master.property('DESCRIPTION')!.text, 'New');
    expect(master.property('X-ALT-DESC'), isNull);
    expect(master.property('X-MOZ-GENERATION')!.rawValue, '3');

    final updated = CalendarResource(
      calendar: _calendar,
      href: source.resource.href,
      etag: '"2"',
      raw: html.replaceFirst('<p>Old</p>', '<p>Old <a href="x">link</a></p>'),
    );
    expect(
      EventResource(source.resource, source, _local).conflicts(
        EventResource(updated, source, _local),
        EventPatch(before, _changes(before, notes: 'New')),
        EditScope.all,
      ),
      isTrue,
    );
  });
  for (final (rule, expected, delta) in [
    (
      'FREQ=WEEKLY;BYDAY=MO,FR;COUNT=8;WKST=MO',
      'FREQ=WEEKLY;BYDAY=WE,SU;COUNT=8;WKST=MO',
      const Duration(days: 2),
    ),
    (
      'FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=MO,WE',
      'FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=TU,TH',
      const Duration(days: 1),
    ),
  ]) {
    test('moves weekly selector $rule without rewriting extra properties', () {
      final series = vcalendar(
        vevent('weekly', [
          'DTSTART;TZID=$_localId:20260323T100000',
          'DTEND;TZID=$_localId:20260323T110000',
          'RRULE:$rule',
          'X-MOZ-GENERATION:7',
        ]),
      );
      final event = _event(series, 23);
      final draft = EventDraft.forEvent(event, _local);
      final source = event.source!;
      final changed = EventResource(source.resource, source, _local)
          .mutate(
            EventPatch(draft, _changes(draft, shift: delta)),
            EditScope.all,
            _now,
          )
          .original!;
      expect(_master(changed).property('RRULE')?.rawValue, expected);
      expect(changed, contains('X-MOZ-GENERATION:7\r\n'));
    });
  }

  test('moves yearly calendar selectors when a day shift is equivalent', () {
    final series = vcalendar(
      vevent('anniversary', [
        'DTSTART;VALUE=DATE:20260331',
        'RRULE:FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=31',
      ]),
    );
    final event = _event(series, 31);
    final draft = EventDraft.forEvent(event, _local);
    final source = event.source!;
    final changed = EventResource(source.resource, source, _local)
        .mutate(
          EventPatch(draft, _changes(draft, shift: const Duration(days: 1))),
          EditScope.all,
          _now,
        )
        .original!;
    expect(
      _master(changed).property('RRULE')?.rawValue,
      'FREQ=YEARLY;BYMONTH=4;BYMONTHDAY=1',
    );
  });

  test(
    'refuses a weekly month-filter move that would change which dates recur',
    () {
      final series = vcalendar(
        vevent('weekly', [
          'DTSTART;VALUE=DATE:20260330',
          'RRULE:FREQ=WEEKLY;BYDAY=MO;BYMONTH=3',
        ]),
      );
      final event = _event(series, 30);
      final draft = EventDraft.forEvent(event, _local);
      final source = event.source!;
      expect(
        () => EventResource(source.resource, source, _local).mutate(
          EventPatch(draft, _changes(draft, shift: const Duration(days: 3))),
          EditScope.all,
          _now,
        ),
        throwsA(isA<UnsupportedEventEdit>()),
      );
    },
  );

  test('first and following edits the same master and leaves untouched children byte-identical', () {
    final extras = vevent('first', [
      'RECURRENCE-ID:20260330T080000Z',
      'DTSTART:20260330T080000Z',
      'SUMMARY:Exception',
      ...removeAlarm,
    ]);
    final series = vcalendar([
      ...vevent('first', [
        'DTSTART:20260323T080000Z',
        'RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=5',
        'X-KASHCAL:untouched',
        'CREATED:20260302T080000Z',
      ]),
      ...extras,
    ]);
    final event = _event(series, 23);
    final draft = EventDraft.forEvent(event, _local);
    final source = event.source!;
    final result = EventResource(source.resource, source, _local).mutate(
      EventPatch(draft, _changes(draft, title: 'Edited')),
      EditScope.following,
      _now,
    );
    expect(result.next, isNull);
    final master = _master(result.original!);
    expect(master.property('UID')?.rawValue, 'first');
    expect(master.property('CREATED')?.rawValue, '20260302T080000Z');
    expect(master.property('X-KASHCAL')?.rawValue, 'untouched');
    expect(master.property('SUMMARY')?.text, 'Edited');
    expect(
      _root(result.original!).components('VEVENT').last.serialize(),
      '${extras.join('\r\n')}\r\n',
    );
  });

  test('moves only undisturbed override times with master while shifting every identity', () {
    final series = vcalendar([
      ...vevent('series', [
        'DTSTART;TZID=$_localId:20260324T100000',
        'DURATION:PT1H',
        'RRULE:FREQ=DAILY;COUNT=8',
      ]),
      ...vevent('series', [
        'RECURRENCE-ID:20260328T090000Z',
        'DTSTART:20260328T090000Z',
        'DTEND:20260328T100000Z',
        'SUMMARY:Rename only',
        ...removeAlarm,
      ]),
      ...vevent('series', [
        'RECURRENCE-ID:20260329T080000Z',
        'DTSTART:20260329T080000Z',
        'DTEND:20260329T100000Z',
        'SUMMARY:Resized',
      ]),
      ...vevent('series', [
        'RECURRENCE-ID:20260330T080000Z',
        'SUMMARY:Inherited times',
      ]),
    ]);
    final event = _event(series, 24);
    final draft = EventDraft.forEvent(event, _local);
    final source = event.source!;
    final result = EventResource(source.resource, source, _local)
        .mutate(
          EventPatch(draft, _changes(draft, shift: const Duration(days: 1))),
          EditScope.all,
          _now,
        )
        .original!;
    final nodes = _root(result).components('VEVENT').toList();
    expect(nodes[1].property('RECURRENCE-ID')?.rawValue, '20260329T080000Z');
    expect(nodes[1].property('DTSTART')?.rawValue, '20260329T080000Z');
    expect(nodes[1].property('DTEND')?.rawValue, '20260329T090000Z');
    expect(
      nodes[1].components('VALARM').single.serialize(),
      '${removeAlarm.join('\r\n')}\r\n',
    );
    expect(nodes[2].property('RECURRENCE-ID')?.rawValue, '20260330T080000Z');
    expect(nodes[2].property('DTSTART')?.rawValue, '20260329T080000Z');
    expect(nodes[2].property('DTEND')?.rawValue, '20260329T100000Z');
    expect(nodes[3].property('RECURRENCE-ID')?.rawValue, '20260331T080000Z');
    expect(nodes[3].property('DTSTART'), isNull);
  });
  test('a reminder removed for all occurrences leaves other alarms and reaches detached copies', () {
    List<String> alarm(String uid, String trigger) => [
      'BEGIN:VALARM',
      'UID:$uid',
      'ACTION:DISPLAY',
      'DESCRIPTION:Reminder',
      'TRIGGER:-$trigger',
      'END:VALARM',
    ];
    final series = vcalendar([
      ...vevent('alarms', [
        'SUMMARY:Series',
        'DTSTART;TZID=$_localId:20260324T090000',
        'DURATION:PT1H',
        'RRULE:FREQ=DAILY;COUNT=5',
        ...alarm('series', 'P1D'),
      ]),
      ...vevent('alarms', [
        'SUMMARY:Moved',
        'RECURRENCE-ID;TZID=$_localId:20260325T090000',
        'DTSTART;TZID=$_localId:20260325T100000',
        'DURATION:PT1H',
        ...alarm('moved', 'PT5M'),
      ]),
      ...vevent('alarms', [
        'SUMMARY:Copied',
        'RECURRENCE-ID;TZID=$_localId:20260326T090000',
        'DTSTART;TZID=$_localId:20260326T110000',
        'DURATION:PT1H',
        ...alarm('series', 'P1D'),
      ]),
      ...vevent('alarms', [
        'SUMMARY:Retimed',
        'RECURRENCE-ID;TZID=$_localId:20260327T090000',
        'DTSTART;TZID=$_localId:20260327T110000',
        'DURATION:PT1H',
        ...alarm('series', 'PT30M'),
      ]),
    ]);
    Map<String, List<String?>> alarmsAfterRemoving(int day) {
      final event = _event(series, day);
      final draft = EventDraft.forEvent(event, _local);
      expect(draft.alarms, hasLength(1));
      final source = event.source!;
      final result = EventResource(source.resource, source, _local)
          .mutate(
            EventPatch(draft, _changes(draft, alarms: [])),
            EditScope.all,
            _now,
          )
          .original!;
      return {
        for (final node in _root(result).components('VEVENT'))
          node.property('SUMMARY')!.rawValue: [
            for (final alarm in node.components('VALARM'))
              alarm.property('UID')?.rawValue,
          ],
      };
    }

    expect(alarmsAfterRemoving(25), {
      'Series': ['series'],
      'Moved': <String?>[],
      'Copied': ['series'],
      'Retimed': ['series'],
    });
    expect(alarmsAfterRemoving(24), {
      'Series': <String?>[],
      'Moved': ['moved'],
      'Copied': <String?>[],
      'Retimed': ['series'],
    });
  });
  test('a new repeat rule asks before dropping occurrences it no longer produces', () {
    final series = vcalendar([
      ...vevent('rule', [
        'SUMMARY:Series',
        'DTSTART;TZID=$_localId:20260324T090000',
        'DURATION:PT1H',
        'RRULE:FREQ=DAILY;COUNT=3',
      ]),
      ...vevent('rule', [
        'SUMMARY:Moved',
        'RECURRENCE-ID;TZID=$_localId:20260325T090000',
        'DTSTART;TZID=$_localId:20260325T110000',
        'DURATION:PT1H',
      ]),
    ]);
    final event = _event(series, 24);
    final before = EventDraft.forEvent(event, _local);
    EventDraft repeating(String? rule) => EventDraft(
      calendar: before.calendar,
      title: before.title,
      rule: rule,
      times: before.times,
      location: before.location,
      notes: before.notes,
      alarms: before.alarms,
    );
    final writer = EventResource(event.source!.resource, event.source!, _local);

    final longer = writer
        .mutate(
          EventPatch(before, repeating('FREQ=DAILY;COUNT=5')),
          EditScope.all,
          _now,
        )
        .original!;
    expect(_root(longer).components('VEVENT'), hasLength(2));

    Set<String> detached(EventResource resource, EventPatch patch) {
      try {
        resource.mutate(patch, EditScope.all, _now);
      } on DetachedOccurrences catch (error) {
        return error.occurrences;
      }
      fail('expected a question about detached occurrences');
    }

    final shown = detached(writer, EventPatch(before, repeating(null)));
    expect(shown, hasLength(1));
    final single = writer
        .mutate(
          EventPatch(before, repeating(null), dropDetached: shown),
          EditScope.all,
          _now,
        )
        .original!;
    expect(_root(single).components('VEVENT').single.property('RRULE'), isNull);
    expect(single, isNot(contains('RECURRENCE-ID')));

    // Another client detached one more occurrence while the question was open.
    final busier = series.replaceFirst(
      'END:VCALENDAR',
      [
        ...vevent('rule', [
          'SUMMARY:Elsewhere',
          'RECURRENCE-ID;TZID=$_localId:20260326T090000',
          'DTSTART;TZID=$_localId:20260326T120000',
          'DURATION:PT1H',
        ]),
        'END:VCALENDAR',
      ].join('\r\n'),
    );
    final latest = EventResource(
      CalendarResource(
        calendar: event.source!.resource.calendar,
        href: event.source!.resource.href,
        etag: '"elsewhere"',
        raw: busier,
      ),
      event.source!,
      _local,
    );
    final again = detached(
      latest,
      EventPatch(before, repeating(null), dropDetached: shown),
    );
    expect(again, hasLength(2));
    expect(again, containsAll(shown));
  });

  test('this and following with a new rule asks before dropping occurrences it no longer produces', () {
    final series = vcalendar([
      ...vevent('split', [
        'SUMMARY:Series',
        'DTSTART;TZID=$_localId:20260324T090000',
        'DURATION:PT1H',
        'RRULE:FREQ=DAILY;COUNT=20',
      ]),
      ...vevent('split', [
        'SUMMARY:Kept',
        'RECURRENCE-ID;TZID=$_localId:20260325T090000',
        'DTSTART;TZID=$_localId:20260325T110000',
        'DURATION:PT1H',
      ]),
      ...vevent('split', [
        'SUMMARY:Outside',
        'RECURRENCE-ID;TZID=$_localId:20260328T090000',
        'DTSTART;TZID=$_localId:20260328T110000',
        'DURATION:PT1H',
      ]),
      ...vevent('split', [
        'SUMMARY:Weekly',
        'RECURRENCE-ID;TZID=$_localId:20260403T090000',
        'DTSTART;TZID=$_localId:20260403T110000',
        'DURATION:PT1H',
      ]),
    ]);
    final event = _event(series, 27);
    final before = EventDraft.forEvent(event, _local);
    final patch = EventPatch(
      before,
      EventDraft(
        calendar: before.calendar,
        title: before.title,
        rule: 'FREQ=WEEKLY',
        times: before.times,
        location: before.location,
        notes: before.notes,
        alarms: before.alarms,
      ),
    );
    final resource = EventResource(
      event.source!.resource,
      event.source!,
      _local,
    );
    late Set<String> shown;
    expect(
      () => resource.mutate(patch, EditScope.following, _now, newUid: 'next'),
      throwsA(
        isA<DetachedOccurrences>().having(
          (error) {
            shown = error.occurrences;
            return error.count;
          },
          'count',
          1,
        ),
      ),
    );
    expect(shown.single, contains('SUMMARY:Outside'));
    final result = resource.mutate(
      EventPatch(patch.before, patch.after, dropDetached: shown),
      EditScope.following,
      _now,
      newUid: 'next',
    );
    final kept = [
      for (final node in _root(result.original!).components('VEVENT'))
        node.property('SUMMARY')!.rawValue,
    ];
    final next = [
      for (final node in _root(result.next!).components('VEVENT'))
        node.property('SUMMARY')!.rawValue,
    ];
    expect(kept, ['Series', 'Kept']);
    expect(next, ['Series', 'Weekly']);
  });
}
