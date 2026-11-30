import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_file.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ical_fixtures.dart';

void main() {
  test('separates event UIDs and preserves raw exceptions and time zones', () {
    final first = vcalendar([
      'METHOD:PUBLISH',
      'X-WR-CALNAME:Private export',
      ...vevent('one', ['DTSTART:20260325T080000Z', 'X-UNKNOWN:Keep me']),
      ...vevent('one', [
        'RECURRENCE-ID:20260326T080000Z',
        'DTSTART:20260326T083000Z',
      ]),
    ]);
    final second = vcalendar(vevent('two', ['DTSTART;VALUE=DATE:20260324']));
    final objects = importCalendarObjects(utf8.encode('$first$second'));
    expect(objects, hasLength(2));
    expect(objects.first.components('VEVENT'), hasLength(2));
    expect(objects.first.property('METHOD'), isNull);
    expect(objects.first.property('X-WR-CALNAME')?.text, 'Private export');
    expect(objects.first.serialize(), contains('X-UNKNOWN:Keep me\r\n'));
  });

  test('rejects malformed import and refuses exception-only series before any writes', () {
    expect(() => importCalendarObjects([0xff]), throwsFormatException);
    expect(
      () => importCalendarObjects(
        utf8.encode(
          vcalendar(vevent('one', ['RECURRENCE-ID:20260326T080000Z'])),
        ),
      ),
      throwsFormatException,
    );
  });

  test('keeps separate time zone definitions with the same ID in a calendar export', () {
    final calendar = Uri.parse('http://127.0.0.1:18142/easycalendar/work/');
    CalendarResource resource(String id, String offset) => CalendarResource(
      calendar: calendar,
      href: calendar.resolve('$id.ics'),
      etag: '"1"',
      raw: vcalendar([
        'BEGIN:VTIMEZONE',
        'TZID:Staff',
        'BEGIN:STANDARD',
        'DTSTART:20260101T000000',
        'TZOFFSETFROM:$offset',
        'TZOFFSETTO:$offset',
        'END:STANDARD',
        'END:VTIMEZONE',
        ...vevent(id, [
          'DTSTART;TZID=Staff:20260325T120000',
          'X-UNKNOWN:Retained',
        ]),
      ]),
    );
    final exported = IcalDocument.parse(
      calendarExport([
        resource('first', '+0100'),
        resource('second', '+0200'),
        resource('third', '+0200'),
      ]),
    ).calendars.single;
    final zones = exported.components('VTIMEZONE').toList();
    final starts = exported
        .components('VEVENT')
        .map((event) => event.property('DTSTART'));
    expect(zones, hasLength(2));
    final alias = zones.last.property('TZID')!.text;
    expect(alias, isNot('Staff'));
    expect(starts.map((start) => start?.parameter('TZID')), [
      'Staff',
      alias,
      alias,
    ]);
    expect(
      zones.last.components('STANDARD').single.property('TZOFFSETTO')?.rawValue,
      '+0200',
    );
  });
}
