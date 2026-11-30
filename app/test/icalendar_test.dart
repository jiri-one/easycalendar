import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ical_fixtures.dart';

void main() {
  final clients = {
    'Thunderbird': vcalendar([
      'BEGIN:VTIMEZONE',
      'TZID:Europe/Prague',
      'BEGIN:STANDARD',
      'DTSTART:19701025T030000',
      'TZOFFSETFROM:+0200',
      'TZOFFSETTO:+0100',
      'RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU',
      'END:STANDARD',
      'END:VTIMEZONE',
      ...vevent('thunderbird', [
        'SUMMARY:Schůzka se Šárkou',
        'ORGANIZER;CN="Alice; R&D: EU":mailto:alice@example.invalid',
        'ATTENDEE;CN="Bára ^\'Bar^\'";PARTSTAT=ACCEPTED:mailto:bara@example.invalid',
        'BEGIN:VALARM',
        'ACTION:DISPLAY',
        'TRIGGER:-PT5M',
        'DESCRIPTION:Alarm',
        'END:VALARM',
      ]),
    ]),
    'Evolution': vcalendar([
      ...vevent('evolution', [
        'DTSTART;TZID=/freeassociation.sourceforge.net/Europe/Prague:20260407T084500',
        'DTEND;TZID=/freeassociation.sourceforge.net/Europe/Prague:20260407T094500',
        'X-EVOLUTION-NEEDS-REPLY:TRUE',
        r'DESCRIPTION:Jedna\, dvě\; tři\nDalší řádek',
      ]),
    ]),
    'KashCal': vcalendar([
      ...vevent('kashcal', [
        'DTSTART;VALUE=DATE:20260913',
        'DTEND;VALUE=DATE:20260915',
        'COLOR:slategray',
        'X-KASHCAL-CUSTOM:neměnit',
        'BEGIN:VALARM',
        'TRIGGER:-PT47M',
        'ACTION:DISPLAY',
        'END:VALARM',
      ]),
    ], newline: '\n'),
    'Google': vcalendar([
      ...vevent('google', [
        'DTSTART:20260615T130000Z',
        'RRULE:FREQ=WEEKLY;BYDAY=MO,WE',
        'EXDATE:20260617T130000Z',
        'X-GOOGLE-CONFERENCE:https://example.invalid/',
        ' long-line',
        '\t-more',
      ]),
    ]),
    'Apple':
        '\uFEFF${vcalendar([
          ...vevent('apple', ['X-APPLE-STRUCTURED-LOCATION;VALUE=URI;', '\tX-APPLE-RADIUS=50;X-TITLE="Praha; ČR":geo:50.088,14.42', 'SUMMARY:Výlet do Prahy']),
          'BEGIN:VTODO',
          'UID:apple-task',
          'X-APPLE-TRAVEL-ADVISORY-BEHAVIOR:AUTOMATIC',
          'END:VTODO',
        ])}',
    'Outlook': vcalendar([
      ...vevent('outlook', [
        'SUMMARY:Demo',
        'DTSTART;TZID="Central Europe Standard Time":20260615T150000',
        'X-MICROSOFT-CDO-BUSYSTATUS:BUSY',
        'X-MICROSOFT-DISALLOW-COUNTER:TRUE',
      ]),
      'BEGIN:X-FUTURE-COMPONENT',
      'X-FUTURE-THING;X-UNKNOWN="úkol: práce":abc',
      'END:X-FUTURE-COMPONENT',
    ]).trimRight(),
  };
  for (final MapEntry(key: client, value: original) in clients.entries) {
    test('round trips $client-style data byte for byte', () {
      expect(
        utf8.encode(IcalDocument.parse(original).serialize()),
        utf8.encode(original),
      );
    });
  }

  test('reads a calendar with a UTF-8 BOM', () {
    final root = IcalDocument.parse(clients['Apple']!).calendars.single;
    expect(
      root.components('VEVENT').single.property('SUMMARY')!.text,
      'Výlet do Prahy',
    );
    expect(root.components('VTODO'), hasLength(1));
  });

  test('changes a single property without serializing its neighbors again', () {
    final input = clients['Thunderbird']!;
    final document = IcalDocument.parse(input);
    final root = document.calendars.single;
    final event = root.components('VEVENT').single;
    final organizer = event.property('ORGANIZER')!;
    expect(organizer.parameter('CN'), 'Alice; R&D: EU');
    expect(event.property('ATTENDEE')!.parameter('CN'), 'Bára "Bar"');
    final summary = event.property('SUMMARY')!;
    final edited = event.replacing(
      summary,
      summary.withRawValue('Nová schůzka'),
    );
    final result = document
        .replacing(root, root.replacing(event, edited))
        .serialize();
    expect(
      result,
      input.replaceFirst('SUMMARY:Schůzka se Šárkou', 'SUMMARY:Nová schůzka'),
    );
    expect(
      root.components('VTIMEZONE').single.components('STANDARD'),
      hasLength(1),
    );
    expect(event.components('VALARM'), hasLength(1));
    expect(summary.withRawValue(summary.rawValue), same(summary));
  });

  test('folds replacements at UTF-8 boundaries and preserves mixed endings', () {
    const raw =
        'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\nSUMMARY:old\rEND:VEVENT\r\nEND:VCALENDAR';
    final doc = IcalDocument.parse(raw);
    final root = doc.calendars.single;
    final event = root.components('VEVENT').single;
    final old = event.property('SUMMARY')!;
    final text = 'Příliš žluťoučký kůň ' * 12;
    final changed = old.withRawValue(text);
    for (final line in changed.serialize().split('\r')) {
      expect(utf8.encode(line).length, lessThanOrEqualTo(75));
    }
    final modified = doc.replacing(
      root,
      root.replacing(event, event.replacing(old, changed)),
    );
    expect(
      modified.serialize(),
      raw.replaceFirst('SUMMARY:old\r', changed.serialize()),
    );
    expect(
      IcalDocument.parse(modified.serialize()).calendars.single
          .components('VEVENT')
          .single
          .property('SUMMARY')!
          .rawValue,
      text,
    );
    expect(() => old.withRawValue('x\r\nEND:VEVENT'), throwsArgumentError);
  });

  test('preserves malformed text and reads a standalone task', () {
    const raw =
        'odd preamble\r\nBEGIN:VCALENDAR\nBEGIN:VTODO\r\nSUMMARY:Úkol\n';
    final document = IcalDocument.parse(raw);
    expect(document.serialize(), raw);
    expect(
      document.calendars.single
          .components('VTODO')
          .single
          .property('SUMMARY')!
          .text,
      'Úkol',
    );
  });

  test('shapes conditional writes and surfaces 412', () {
    final path = Uri.parse('http://127.0.0.1:18142/home/personal/');
    CalendarResource resource(String etag) => CalendarResource(
      calendar: path,
      href: path.resolve('1.ics'),
      etag: etag,
      raw: '',
    );
    final update = ResourcePrecondition.existing(resource('"abc"'));
    expect(update.headers, {'If-Match': '"abc"'});
    expect(const ResourcePrecondition.newResource().headers, {
      'If-None-Match': '*',
    });
    expect(() => update.checkStatus(412), throwsA(isA<ResourceConflict>()));
    for (final tag in ['', '*', 'W/"abc"', '"abc", "xyz"']) {
      expect(
        () => ResourcePrecondition.existing(resource(tag)),
        throwsA(isA<UnusableResourceEtag>()),
      );
    }
  });
}
