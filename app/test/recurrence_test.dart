import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/ical_fixtures.dart';

void main() {
  late tz.Location prague;
  final endpoint = Uri.parse('http://127.0.0.1:18142/home/');
  setUpAll(() {
    zones.initializeTimeZones();
    prague = tz.getLocation('Europe/Prague');
  });

  EventIndex index(List<String> lines, {tz.Location? zone}) => EventIndex(
    CalendarSnapshot(
      [CalendarInfo(href: endpoint, name: 'Kalendář')],
      [
        CalendarResource(
          calendar: endpoint,
          href: endpoint.resolve('series.ics'),
          etag: '"test"',
          raw: vcalendar(lines),
        ),
      ],
    ),
    zone ?? prague,
  );

  List<DateTime> utc(List<CalendarEvent> events) =>
      events.map((event) => event.start.toUtc()).toList();

  test('Prague recurrence skips the spring gap and counts valid instances', () {
    final events = index(
      vevent('spring', [
        'DTSTART;TZID=/freeassociation.sourceforge.net/Europe/Prague:20260327T023000',
        'RRULE:FREQ=DAILY;COUNT=4',
        'DURATION:PT45M',
      ]),
    ).between(DateTime.utc(2026, 3, 26), DateTime.utc(2026, 4, 2));
    expect(utc(events), [
      DateTime.utc(2026, 3, 27, 1, 30),
      DateTime.utc(2026, 3, 28, 1, 30),
      DateTime.utc(2026, 3, 30, 0, 30),
      DateTime.utc(2026, 3, 31, 0, 30),
    ]);
    expect(events.map((event) => event.start.hour), everyElement(2));
    expect(
      events.map((event) => event.end.difference(event.start).inMinutes),
      everyElement(45),
    );
  });

  test(
    'chooses the first fall-fold instant and applies UTC UNTIL inclusively',
    () {
      final events = index(
        vevent('fall', [
          'DTSTART;TZID="Central Europe Standard Time":20261024T023000',
          'RRULE:FREQ=DAILY;UNTIL=20261025T003000Z',
        ]),
      ).between(DateTime.utc(2026, 10, 23), DateTime.utc(2026, 10, 29));
      expect(utc(events), [
        DateTime.utc(2026, 10, 24, 0, 30),
        DateTime.utc(2026, 10, 25, 0, 30),
      ]);
      expect(
        resolveCalendarZone('Pacific Standard Time')!.name,
        'America/Los_Angeles',
      );
    },
  );

  test(
    'treats DATE as civil and DTEND as exclusive in a remote display zone',
    () {
      final events = index(
        vevent('trip', [
          'DTSTART;VALUE=DATE:20260327',
          'DTEND;VALUE=DATE:20260329',
          'RRULE:FREQ=WEEKLY;COUNT=2',
        ]),
        zone: tz.getLocation('America/Los_Angeles'),
      );
      expect(
        events
            .between(DateTime.utc(2026, 3, 28), DateTime.utc(2026, 3, 29))
            .single
            .end,
        DateTime.utc(2026, 3, 29),
      );
      expect(
        events.between(DateTime.utc(2026, 3, 29), DateTime.utc(2026, 3, 30)),
        isEmpty,
      );
      expect(
        events
            .between(DateTime.utc(2026, 4, 3), DateTime.utc(2026, 4, 4))
            .single
            .start,
        DateTime.utc(2026, 4, 3),
      );
    },
  );

  test(
    'supports floating time and distinguishes nominal days from elapsed hours',
    () {
      final events = index([
        ...vevent('floating', [
          'DTSTART:20260328T103000',
          'DURATION:P1D',
          'SUMMARY:Nominal',
        ]),
        ...vevent('elapsed', [
          'DTSTART:20260328T103000',
          'DURATION:PT24H',
          'SUMMARY:Elapsed',
        ]),
        ...vevent('point', ['DTSTART:20260330T003000Z', 'SUMMARY:Point']),
      ]).between(DateTime.utc(2026, 3, 28), DateTime.utc(2026, 4, 1));
      final byTitle = {for (final event in events) event.title: event};
      expect(byTitle['Nominal']!.end.hour, 10);
      expect(
        byTitle['Nominal']!.end.difference(byTitle['Nominal']!.start).inHours,
        23,
      );
      expect(byTitle['Elapsed']!.end.hour, 11);
      expect(byTitle['Point']!.end, byTitle['Point']!.start);
    },
  );

  test('deduplicates, revises and cancels recurrence instances by id', () {
    final events = index([
      ...vevent('meeting', [
        'SUMMARY:Original',
        'DTSTART:20260401T110000Z',
        'DTEND:20260401T120000Z',
        'RRULE:FREQ=DAILY;COUNT=5',
        'EXDATE:20260402T110000Z',
        'RDATE:20260401T110000Z',
        'RDATE;VALUE=PERIOD:20260408T110000Z/PT2H',
      ]),
      ...vevent('meeting', [
        'RECURRENCE-ID:20260403T110000Z',
        'STATUS:CANCELLED',
      ]),
      ...vevent('meeting', [
        'RECURRENCE-ID:20260405T110000Z',
        'DTSTART:20260411T114500Z',
        'SUMMARY:Moved',
      ]),
    ]).between(DateTime.utc(2026, 4, 1), DateTime.utc(2026, 4, 12));
    expect(utc(events), [
      DateTime.utc(2026, 4, 1, 11),
      DateTime.utc(2026, 4, 4, 11),
      DateTime.utc(2026, 4, 8, 11),
      DateTime.utc(2026, 4, 11, 11, 45),
    ]);
    expect(events[2].end.difference(events[2].start).inHours, 2);
    expect(events.last.end.difference(events.last.start).inHours, 1);
    expect(events.last.title, 'Moved');
  });

  test('applies a THISANDFUTURE wall-clock shift and a later exact override', () {
    final events = index([
      ...vevent('range', [
        'DTSTART;TZID=Europe/Prague:20260325T090000',
        'RRULE:FREQ=WEEKLY;COUNT=4',
        'SUMMARY:Original',
      ]),
      ...vevent('range', [
        'RECURRENCE-ID;TZID=Europe/Prague;RANGE=THISANDFUTURE:20260401T090000',
        'DTSTART;TZID=Europe/Prague:20260401T110000',
        'DURATION:PT45M',
        'SUMMARY:Revised',
      ]),
      ...vevent('range', [
        'RECURRENCE-ID;TZID=Europe/Prague:20260408T090000',
        'DTSTART;TZID=Europe/Prague:20260408T130000',
      ]),
    ]).between(DateTime.utc(2026, 4, 1), DateTime.utc(2026, 4, 16));
    expect(events.map((event) => event.start.hour), [11, 13, 11]);
    expect(events.last.title, 'Revised');
    expect(events.last.end.minute, 45);
  });

  test('supports a non-Monday week start with a multi-week interval', () {
    final events = index(
      vevent('week-start', [
        'DTSTART:19970805T090000Z',
        'RRULE:FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=SU',
      ]),
    ).between(DateTime.utc(1997, 8, 1), DateTime.utc(1997, 9, 1));
    expect(events.map((event) => event.start.day), [5, 17, 19, 31]);
  });

  test(
    'uses BYSETPOS and ignores an invalid rule without losing the start',
    () {
      final events = index([
        ...vevent('last-weekday', [
          'DTSTART:20260130T080000Z',
          'RRULE:FREQ=MONTHLY;COUNT=3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1',
        ]),
        ...vevent('invalid', ['DTSTART:20260218T080000Z', 'RRULE:FREQ=BAD']),
      ]).between(DateTime.utc(2026, 2), DateTime.utc(2026, 4));
      expect(events.map((event) => event.start.day), [18, 27, 31]);
    },
  );
}
