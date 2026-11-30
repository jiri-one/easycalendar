import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;
import 'package:xml/xml.dart';

import '../test/support/ical_fixtures.dart';

final endpoint = Uri.parse('http://127.0.0.1:18142');
final personal = endpoint.resolve('/easycalendar/personal/');
final work = endpoint.resolve('/easycalendar/work/');
const _user = 'easycalendar';
const _password = 'easycalendar-local';

class FixtureClient {
  final http.Client _http = http.Client();
  final written = <Uri>{};

  Future<http.Response> request(String method, Uri uri, {String? body}) async {
    if (uri.origin != endpoint.origin) {
      throw StateError('The test server must be local');
    }
    final request = http.Request(method, uri)
      ..followRedirects = false
      ..headers['Authorization'] =
          'Basic ${base64Encode(utf8.encode('$_user:$_password'))}';
    if (body != null) {
      request.headers['Content-Type'] = method == 'PUT'
          ? 'text/calendar; charset=utf-8'
          : 'application/xml; charset=utf-8';
      request.bodyBytes = utf8.encode(body);
    }
    return http.Response.fromStream(await _http.send(request));
  }

  Future<Uri> put(Uri calendar, String id, String ical) async {
    final href = calendar.resolve('phase1-$id.ics');
    written.add(href);
    final response = await request('PUT', href, body: ical);
    expect(response.statusCode, anyOf(201, 204), reason: response.body);
    return href;
  }

  Future<void> remove(Uri href) async {
    final response = await request('DELETE', href);
    expect(response.statusCode, anyOf(204, 404), reason: response.body);
    written.remove(href);
  }

  Future<void> close() async {
    try {
      for (final href in written.toList()) {
        await remove(href);
      }
    } finally {
      _http.close();
    }
  }
}

void main() {
  late FixtureClient fixture;
  late http.Client httpClient;
  late CalDavClient client;
  late CalendarCache cache;
  late CalendarSync sync;
  late tz.Location prague;
  setUpAll(() {
    zones.initializeTimeZones();
    prague = tz.getLocation('Europe/Prague');
  });
  setUp(() async {
    fixture = FixtureClient();
    httpClient = http.Client();
    client = CalDavClient(
      httpClient,
      Account(secretKey: 'fixture', url: endpoint, username: _user),
      _password,
    );
    cache = await CalendarCache.open(':memory:');
    sync = CalendarSync(cache, client);
  });
  tearDown(() async {
    httpClient.close();
    await cache.close();
    await fixture.close();
  });

  test('discovers calendars via root, well-known and a direct URL using Basic auth', () async {
    final found = await client.discover();
    expect(
      found.map((calendar) => calendar.href),
      unorderedEquals([personal, work]),
    );
    expect(
      found.map((calendar) => calendar.name),
      unorderedEquals(['Personal', 'Work']),
    );
    expect(found.map((calendar) => calendar.readOnly), everyElement(false));
    for (final address in [endpoint.resolve('/.well-known/caldav'), personal]) {
      final other = CalDavClient(
        httpClient,
        Account(secretKey: 'fixture', url: address, username: _user),
        _password,
      );
      expect(
        (await other.discover()).map((calendar) => calendar.href),
        unorderedEquals(address == personal ? [personal] : [personal, work]),
      );
    }
  });

  String calendarObject(String title) => vcalendar(
    vevent('sync-event', [
      'DTSTART;TZID=Europe/Prague:20260601T150000',
      'DTEND;TZID=Europe/Prague:20260601T163000',
      'SUMMARY:$title',
      'X-PRIVATE-FIELD:Value',
      'BEGIN:VALARM',
      'ACTION:DISPLAY',
      'TRIGGER:-PT47M',
      'DESCRIPTION:Alarm',
      'END:VALARM',
    ]),
  );

  test('initial and incremental sync fetch new data, persist visibility and apply deletions', () async {
    final href = await fixture.put(
      personal,
      'sync',
      calendarObject('Původní schůzka'),
    );
    final task = await fixture.put(
      work,
      'task',
      vcalendar([
        'BEGIN:VTODO',
        'UID:phase1-task',
        'DTSTAMP:20260101T000000Z',
        'DUE:20260601T170000Z',
        'SUMMARY:Úkol',
        'END:VTODO',
      ]),
    );
    await sync.run();
    var snapshot = await cache.snapshot();
    final firstToken = snapshot.calendars
        .singleWhere((calendar) => calendar.href == personal)
        .syncToken;
    expect(firstToken, isNotEmpty);
    final initial = snapshot.resources.singleWhere((item) => item.href == href);
    final get = await fixture.request('GET', href);
    expect(utf8.encode(initial.raw), get.bodyBytes);
    expect(initial.etag, get.headers['etag']);
    expect(
      snapshot.resources
          .singleWhere((item) => item.href == task)
          .parse()
          .calendars
          .single
          .components('VTODO'),
      hasLength(1),
    );
    await cache.setVisible(personal, false);
    await fixture.put(personal, 'sync', calendarObject('Upravená schůzka'));
    final extra = await fixture.put(
      personal,
      'new',
      vcalendar(
        vevent('extra', ['DTSTART:20260602T080000Z', 'SUMMARY:Nová událost']),
      ),
    );
    await fixture.remove(task);
    await sync.run();
    snapshot = await cache.snapshot();
    final updatedCalendar = snapshot.calendars.singleWhere(
      (calendar) => calendar.href == personal,
    );
    expect(updatedCalendar.syncToken, isNot(firstToken));
    expect(updatedCalendar.visible, isFalse);
    final resources = {for (final item in snapshot.resources) item.href: item};
    expect(resources[href]!.raw, contains('Upravená schůzka'));
    expect(resources[href]!.etag, isNot(initial.etag));
    expect(resources[extra], isNotNull);
    expect(resources[task], isNull);
    expect(
      EventIndex(
        snapshot,
        prague,
      ).between(DateTime.utc(2026, 6), DateTime.utc(2026, 7)),
      isEmpty,
    );
    await fixture.remove(href);
    await fixture.remove(extra);
    await sync.run();
    expect((await cache.snapshot()).resources, isEmpty);
  });

  test(
    'detects DAViCal Go returning a full listing for a stale numeric token',
    () async {
      final href = await fixture.put(
        personal,
        'expired',
        calendarObject('Expired'),
      );
      final kept = await fixture.put(
        personal,
        'kept',
        vcalendar(vevent('kept', ['DTSTART:20260603T080000Z', 'SUMMARY:Kept'])),
      );
      await sync.run();
      expect(
        (await cache.snapshot()).resources.map((item) => item.href),
        unorderedEquals([href, kept]),
      );
      await fixture.remove(href);
      await cache.apply(personal, 'data:,999999999', {});
      await sync.run();
      expect((await cache.snapshot()).resources.map((item) => item.href), [
        kept,
      ]);
      expect(
        (await cache.calendars())
            .firstWhere((calendar) => calendar.href == personal)
            .syncToken,
        isNot('data:,999999999'),
      );
    },
  );

  test(
    'matches DAViCal expansion for zoned, UTC, floating and all-day rules',
    () async {
      final corpus = {
        'spring': [
          'DTSTART;TZID=Europe/Prague:20260323T093000',
          'DURATION:PT45M',
          'RRULE:FREQ=WEEKLY;COUNT=5;BYDAY=MO,TH',
          'EXDATE;TZID=Europe/Prague:20260402T093000',
        ],
        'fold': [
          'DTSTART;TZID=Europe/Prague:20261022T104500',
          'DURATION:PT45M',
          'RRULE:FREQ=DAILY;COUNT=5',
        ],
        'utc': [
          'DTSTART:20260331T173000Z',
          'DURATION:PT20M',
          'RRULE:FREQ=MONTHLY;COUNT=4;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1',
        ],
        'floating': [
          'DTSTART:20260328T140000',
          'DURATION:PT1H',
          'RRULE:FREQ=DAILY;COUNT=4',
        ],
        'date': [
          'DTSTART;VALUE=DATE:20260328',
          'DTEND;VALUE=DATE:20260330',
          'RRULE:FREQ=WEEKLY;COUNT=2',
        ],
      };
      for (final MapEntry(key: id, value: lines) in corpus.entries) {
        await fixture.put(
          personal,
          id,
          vcalendar(vevent('oracle-$id', ['SUMMARY:$id', ...lines])),
        );
      }
      await sync.run();
      final actual = EventIndex(
        await cache.snapshot(),
        prague,
      ).between(DateTime.utc(2026, 3, 20), DateTime.utc(2026, 11, 1));
      final expanded = await fixture.request(
        'REPORT',
        personal,
        body: '''
<C:calendar-query xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">
<D:prop><C:calendar-data><C:expand start="20260319T230000Z" end="20261031T230000Z"/></C:calendar-data></D:prop>
<C:filter><C:comp-filter name="VCALENDAR"><C:comp-filter name="VEVENT">
<C:time-range start="20260319T230000Z" end="20261031T230000Z"/>
</C:comp-filter></C:comp-filter></C:filter></C:calendar-query>''',
      );
      expect(expanded.statusCode, 207, reason: expanded.body);
      final expected = <String, List<(DateTime, bool)>>{};
      for (final entry in DavMultiStatus.parse(
        utf8.decode(expanded.bodyBytes),
      ).entries) {
        final raw = entry.property(caldav, 'calendar-data')?.innerText;
        if (raw == null) continue;
        for (final root in IcalDocument.parse(raw).calendars) {
          for (final event in root.components('VEVENT')) {
            final title = event.property('SUMMARY')!.text;
            final start = event.property('DTSTART')!;
            final date = IcalDate.parse(
              start.rawValue,
              prague,
              tzid: start.parameter('TZID'),
            );
            expected.putIfAbsent(title, () => []).add((
              title == 'floating' ? date.wall : date.instant()!,
              date.allDay,
            ));
          }
        }
      }
      for (final name in corpus.keys) {
        expect(expected[name], isNotEmpty, reason: name);
        expect(
          actual
              .where((event) => event.title == name)
              .map(
                (event) => (
                  name == 'floating'
                      ? wallClock(event.start)
                      : event.start.toUtc(),
                  event.allDay,
                ),
              ),
          unorderedEquals(expected[name]!),
          reason: name,
        );
      }
    },
  );
}
