import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/ical_fixtures.dart';

final _calendar = Uri.parse('http://127.0.0.1:18142/easycalendar/personal/');
final _now = DateTime.utc(2026, 11, 30, 8);
late tz.Location _local;

CalendarResource _resource(String raw, [String etag = '"1"']) =>
    CalendarResource(
      calendar: _calendar,
      href: _calendar.resolve('birthday.ics'),
      etag: etag,
      raw: raw,
    );

List<CalendarEvent> _events(String raw, DateTime first, DateTime last) =>
    EventIndex(
      CalendarSnapshot(
        [CalendarInfo(href: _calendar, name: 'Test', readOnly: false)],
        [_resource(raw)],
      ),
      _local,
    ).between(first, last);

CalendarEvent _event(String raw) =>
    _events(raw, DateTime.utc(2026, 11, 1), DateTime.utc(2026, 12, 1)).single;

IcalComponent _master(String raw) =>
    IcalDocument.parse(raw).calendars.single
        .components('VEVENT')
        .singleWhere((event) => event.property('RECURRENCE-ID') == null);

EventDraft _as(EventDraft before, {EventKind? kind, int? birthYear}) =>
    EventDraft(
      calendar: before.calendar,
      times: before.times,
      title: before.title,
      location: before.location,
      notes: before.notes,
      rule: before.rule,
      alarms: before.alarms,
      kind: kind ?? before.kind,
      birthYear: birthYear ?? before.birthYear,
    );

String _mutated(String raw, EventPatch Function(EventDraft) change) {
  final event = _event(raw);
  final source = event.source!;
  return EventResource(source.resource, source, _local)
      .mutate(change(EventDraft.forEvent(event, _local)), EditScope.all, _now)
      .original!;
}

void main() {
  setUpAll(() {
    zones.initializeTimeZones();
    _local = tz.getLocation('Europe/Prague');
  });

  String birthday(List<String> extra) => vcalendar(
    vevent('skulky', [
      'SUMMARY:Skulkyho narozeniny',
      'DTSTART;VALUE=DATE:20241112',
      'DTEND;VALUE=DATE:20241113',
      'RRULE:FREQ=YEARLY',
      ...extra,
    ]),
  );

  test('a birthday series reports the age of each occurrence', () {
    final raw = vcalendar([
      ...vevent('skulky', [
        'SUMMARY:Skulkyho narozeniny',
        'DTSTART;VALUE=DATE:20241112',
        'DTEND;VALUE=DATE:20241113',
        'RRULE:FREQ=YEARLY',
        'CATEGORIES:Birthday',
        'X-EASYCALENDAR-BIRTH-YEAR:2018',
      ]),
      ...vevent('skulky', [
        'RECURRENCE-ID;VALUE=DATE:20271112',
        'SUMMARY:Oslava u babičky',
        'DTSTART;VALUE=DATE:20271113',
        'DTEND;VALUE=DATE:20271114',
      ]),
    ]);
    final events = _events(
      raw,
      DateTime.utc(2024, 1, 1),
      DateTime.utc(2029, 1, 1),
    );
    expect(
      [for (final event in events) event.kind],
      [for (var i = 0; i < 5; i++) EventKind.birthday],
    );
    expect([for (final event in events) event.age], [6, 7, 8, 9, 10]);
    expect(events[3].title, 'Oslava u babičky');

    final unknown = _event(birthday(['CATEGORIES:Birthday']));
    expect(unknown.kind, EventKind.birthday);
    expect(unknown.age, isNull);
    final born = _event(
      birthday(['CATEGORIES:Birthday', 'X-EASYCALENDAR-BIRTH-YEAR:2026']),
    );
    expect(born.age, isNull);
  });

  test('other clients mark birthdays with a category of any case', () {
    expect(
      _event(birthday(['CATEGORIES:FAMILY,narozeniny'])).kind,
      EventKind.birthday,
    );
    expect(
      _event(birthday(['CATEGORIES:Work', 'CATEGORIES: Birthday '])).kind,
      EventKind.birthday,
    );
    expect(
      _event(birthday([r'CATEGORIES:Rodina\,Narozeniny'])).kind,
      EventKind.event,
    );
    expect(
      _event(birthday(['X-EASYCALENDAR-BIRTH-YEAR:2018'])).kind,
      EventKind.event,
    );
    expect(_event(birthday(['X-EASYCALENDAR-BIRTH-YEAR:2018'])).age, isNull);
    expect(icalTextList(r'Rodina\, přátelé,Birthday,a\\b'), [
      'Rodina, přátelé',
      'Birthday',
      r'a\b',
    ]);
  });

  test('a birthday adds its category and year and keeps the rest', () {
    final raw = birthday([
      r'CATEGORIES:Rodina\, přátelé,Family',
      'X-MOZ-GENERATION:4',
    ]);
    final result = _mutated(
      raw,
      (before) => EventPatch(
        before,
        _as(before, kind: EventKind.birthday, birthYear: 2018),
      ),
    );
    final master = _master(result);
    expect(
      [for (final p in master.properties('CATEGORIES')) p.rawValue],
      [r'Rodina\, přátelé,Family', 'Birthday'],
    );
    expect(master.property(birthYearProperty)!.rawValue, '2018');
    expect(result, contains('X-MOZ-GENERATION:4\r\n'));
    expect(result, contains('RRULE:FREQ=YEARLY\r\n'));
    final updated = _event(result);
    expect(updated.kind, EventKind.birthday);
    expect(updated.age, 8);
  });

  test('another kind removes only the birthday category values', () {
    final raw = birthday([
      'CATEGORIES:Family,Birthday',
      'CATEGORIES:Narozeniny',
      r'CATEGORIES;LANGUAGE=cs:Rodina\, přátelé,narozeniny',
      'X-EASYCALENDAR-BIRTH-YEAR:1985',
    ]);
    final result = _mutated(
      raw,
      (before) => EventPatch(before, _as(before, kind: EventKind.event)),
    );
    final master = _master(result);
    expect(
      [for (final p in master.properties('CATEGORIES')) p.serialize()],
      ['CATEGORIES:Family\r\n', 'CATEGORIES;LANGUAGE=cs:Rodina\\, přátelé\r\n'],
    );
    expect(master.property(birthYearProperty)!.rawValue, '1985');
    expect(_event(result).kind, EventKind.event);
  });

  test('a new age rewrites only the birth year', () {
    final raw = birthday([
      'CATEGORIES:Birthday',
      'X-EASYCALENDAR-BIRTH-YEAR:1985',
    ]);
    final result = _mutated(
      raw,
      (before) => EventPatch(before, _as(before, birthYear: 1986)),
    );
    final lines = result.split('\r\n');
    for (final line in raw.split('\r\n')) {
      if (line.startsWith('DTSTAMP') || line.startsWith(birthYearProperty)) {
        continue;
      }
      expect(lines, contains(line));
    }
    expect(lines, contains('$birthYearProperty:1986'));
    expect(
      _master(result).properties('CATEGORIES').single.rawValue,
      'Birthday',
    );
    expect(_event(result).age, 40);
  });

  test('a series-wide birthday change also reaches edited occurrences', () {
    String series(List<String> master, List<String> edited) => vcalendar([
      ...vevent('skulky', [
        'SUMMARY:Skulkyho narozeniny',
        'DTSTART;VALUE=DATE:20241112',
        'DTEND;VALUE=DATE:20241113',
        'RRULE:FREQ=YEARLY',
        ...master,
      ]),
      ...vevent('skulky', [
        'SUMMARY:Oslava u babičky',
        'RECURRENCE-ID;VALUE=DATE:20261112',
        'DTSTART;VALUE=DATE:20261112',
        'DTEND;VALUE=DATE:20261113',
        ...edited,
      ]),
    ]);
    List<IcalComponent> nodes(String raw) =>
        IcalDocument.parse(raw).calendars.single.components('VEVENT').toList();
    List<String> categories(IcalComponent node) => [
      for (final property in node.properties('CATEGORIES'))
        property.serialize().trim(),
    ];

    final birthday = series(
      ['CATEGORIES:Family,Birthday', 'X-EASYCALENDAR-BIRTH-YEAR:2018'],
      [
        'CATEGORIES;LANGUAGE=en:Birthday,Family',
        'X-EASYCALENDAR-BIRTH-YEAR:2018',
      ],
    );
    final plain = nodes(
      _mutated(
        birthday,
        (before) => EventPatch(before, _as(before, kind: EventKind.event)),
      ),
    );
    expect(plain.map(categories), [
      ['CATEGORIES:Family'],
      ['CATEGORIES;LANGUAGE=en:Family'],
    ]);

    final older = nodes(
      _mutated(
        birthday,
        (before) => EventPatch(before, _as(before, birthYear: 2017)),
      ),
    );
    expect(
      [for (final node in older) node.property(birthYearProperty)?.rawValue],
      ['2017', '2017'],
    );

    final marked = nodes(
      _mutated(
        series([], []),
        (before) => EventPatch(
          before,
          _as(before, kind: EventKind.birthday, birthYear: 2018),
        ),
      ),
    );
    expect(marked.map(categories), [
      ['CATEGORIES:Birthday'],
      ['CATEGORIES:Birthday'],
    ]);
    expect(
      [for (final node in marked) node.property(birthYearProperty)?.rawValue],
      ['2018', '2018'],
    );
  });

  test('moving a birthday keeps its kind and year', () {
    final before = EventDraft.forEvent(
      _event(
        birthday(['CATEGORIES:Birthday', 'X-EASYCALENDAR-BIRTH-YEAR:2018']),
      ),
      _local,
    );
    final moved = before.withTimes(
      EventTimes(
        DateTime.utc(2026, 11, 13),
        DateTime.utc(2026, 11, 14),
        allDay: true,
      ),
    );
    final patch = EventPatch(before, moved);
    expect(patch.kindChanged, isFalse);
    expect(patch.birthYearChanged, isFalse);
    expect(patch.names, isNot(contains('CATEGORIES')));
  });

  test('a birthday change conflicts with categories changed elsewhere', () {
    final raw = birthday(['CATEGORIES:Family']);
    final event = _event(raw);
    final source = event.source!;
    final before = EventDraft.forEvent(event, _local);
    final patch = EventPatch(
      before,
      _as(before, kind: EventKind.birthday, birthYear: 2018),
    );
    final elsewhere = EventResource(
      _resource(
        raw.replaceFirst('CATEGORIES:Family', 'CATEGORIES:Friends'),
        '"2"',
      ),
      source,
      _local,
    );
    expect(
      EventResource(
        source.resource,
        source,
        _local,
      ).conflicts(elsewhere, patch, EditScope.all),
      isTrue,
    );
    final untouched = EventResource(
      _resource(
        raw.replaceFirst('SUMMARY:', 'LOCATION:Brno\r\nSUMMARY:'),
        '"2"',
      ),
      source,
      _local,
    );
    expect(
      EventResource(
        source.resource,
        source,
        _local,
      ).conflicts(untouched, patch, EditScope.all),
      isFalse,
    );
  });

  test('a reminder on the day of an all-day event fires after its start', () {
    String trigger(Duration before) =>
        EventAlarm.before(before).component('x').property('TRIGGER')!.rawValue;
    expect(trigger(const Duration(hours: -9)), 'PT9H');
    expect(trigger(const Duration(hours: 15)), '-PT15H');
    expect(trigger(Duration.zero), 'PT0S');
    List<Duration?> decoded(String encoded, {required bool allDay}) => [
      for (final alarm in decodeDefaultAlarms(encoded, allDay: allDay))
        alarm.before,
    ];
    expect(decoded('[-32400, 54000, -86400, "x"]', allDay: true), [
      const Duration(hours: -9),
      const Duration(hours: 15),
    ]);
    expect(decoded('[-32400, 1800]', allDay: false), [
      const Duration(minutes: 30),
    ]);
    expect(decoded('{', allDay: true), isEmpty);
  });

  test('a new birthday is a yearly event with its category and year', () {
    final created = newCalendarEvent(
      EventDraft(
        calendar: _calendar,
        times: EventTimes(
          DateTime.utc(2026, 11, 12),
          DateTime.utc(2026, 11, 13),
          allDay: true,
        ),
        title: 'Skulkyho narozeniny',
        rule: 'FREQ=YEARLY',
        kind: EventKind.birthday,
        birthYear: 2018,
      ),
      'skulky',
      _now,
      _local,
    ).serialize();
    expect(created, contains('CATEGORIES:Birthday\r\n'));
    expect(created, contains('X-EASYCALENDAR-BIRTH-YEAR:2018\r\n'));
    expect(created, contains('RRULE:FREQ=YEARLY\r\n'));
    expect(created, contains('DTSTART;VALUE=DATE:20261112\r\n'));
    final plain = newCalendarEvent(
      EventDraft(
        calendar: _calendar,
        times: EventTimes(
          DateTime.utc(2026, 11, 12),
          DateTime.utc(2026, 11, 13),
          allDay: true,
        ),
        title: 'Plain',
        birthYear: 2018,
      ),
      'plain',
      _now,
      _local,
    ).serialize();
    expect(plain, isNot(contains('CATEGORIES')));
    expect(plain, isNot(contains(birthYearProperty)));
  });
}
