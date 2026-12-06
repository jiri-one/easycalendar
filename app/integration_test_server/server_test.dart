import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_file.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/calendar_zones.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart' show invitationMaster;
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/data/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;
import 'package:xml/xml.dart';

import '../test/support/ical_fixtures.dart';
import 'fixtures.dart';

final personal = testCalendar('personal');
final work = testCalendar('work');

class FixtureClient {
  final http.Client _http = http.Client();
  final written = <Uri>{};

  Future<http.Response> request(
    String method,
    Uri uri, {
    String? body,
    Map<String, String> headers = const {},
  }) async {
    if (uri.origin != endpoint.origin) {
      throw StateError('The test server must be local');
    }
    final request = http.Request(method, uri)
      ..followRedirects = false
      ..headers['Authorization'] = basicAuthorization();
    request.headers.addAll(headers);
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
    client = connect(httpClient);
    cache = await CalendarCache.open(':memory:');
    sync = CalendarSync(cache, client);
  });
  tearDown(() async {
    httpClient.close();
    await cache.close();
    await fixture.close();
  });

  test(
    'renames, recolors and clears a calendar with read before and after',
    () async {
      final created = await client.createCalendar('Before');
      fixture.written.add(created.href);
      final methods = <String>[];
      final tracked = InterceptedClient(httpClient, (request) async {
        methods.add(request.method);
      });
      final managed = connect(tracked);
      final renamed = await managed.updateCalendar(
        created,
        'After private',
        '#517D91',
      );
      expect(renamed.name, 'After private');
      expect(comparableCalendarColor(renamed.color), '#517D91');
      expect(methods, ['PROPFIND', 'PROPPATCH', 'PROPFIND']);
      methods.clear();
      await expectLater(
        managed.updateCalendar(created, 'Stale', '#123456'),
        throwsA(isA<ResourceConflict>()),
      );
      expect(methods, ['PROPFIND']);
      final cleared = await managed.updateCalendar(renamed, renamed.name, null);
      expect(cleared.color, isNull);
    },
  );

  test(
    'offers an update only for a newer file and preserves unrelated properties',
    () async {
      const uid = 'phase4-import-update';
      final old = vcalendar(
        vevent(uid, [
          'SUMMARY:Before',
          'DTSTART:20261130T090000Z',
          'SEQUENCE:1',
          'X-LOCAL:preserve',
        ]),
      );
      final href = await fixture.put(personal, 'phase4-update', old);
      await sync.run();
      final writer = EventWriter(cache, client, prague);
      final newer = vcalendar(
        vevent(uid, [
          'SUMMARY:Updated',
          'DTSTART:20261130T100000Z',
          'SEQUENCE:2',
        ]),
      );
      expect(
        await writer.importFile(
          personal,
          utf8.encode(newer),
          chooseCollision: (collision) async {
            expect(collision.canUpdate, isTrue);
            return ImportChoice.update;
          },
        ),
        1,
      );
      final written = (await client.getResource(personal, href))!;
      expect(written.raw, contains('UID:$uid'));
      expect(written.raw, contains('SUMMARY:Updated'));
      expect(written.raw, contains('X-LOCAL:preserve'));
      expect(
        await writer.importFile(
          personal,
          utf8.encode(old),
          chooseCollision: (collision) async {
            expect(collision.canUpdate, isFalse);
            return ImportChoice.skip;
          },
        ),
        0,
      );
      expect((await client.getResource(personal, href))!.etag, written.etag);
    },
  );

  test(
    'reports collection preconditions and round-trips an escaped name',
    () async {
      final created = await client.createCalendar('Precondition probe');
      fixture.written.add(created.href);
      final (original, etag) = await client.calendarRevision(created.href);
      expect(etag, isStalwart ? isNotNull : isNull);
      final precondition = await fixture.request(
        'PROPPATCH',
        created.href,
        headers: {'If-Match': '"intentionally-obsolete"'},
        body:
            '<D:propertyupdate xmlns:D="DAV:"><D:set><D:prop>'
            '<D:displayname>Stale update</D:displayname>'
            '</D:prop></D:set></D:propertyupdate>',
      );
      expect(precondition.statusCode, etag == null ? 207 : 412);
      expect(
        (await client.readCalendar(created.href)).name,
        etag == null ? 'Stale update' : original.name,
      );
      final escaped = await fixture.request(
        'PROPPATCH',
        created.href,
        body:
            '<D:propertyupdate xmlns:D="DAV:"><D:set><D:prop>'
            '<D:displayname>Planning &amp; review</D:displayname>'
            '</D:prop></D:set></D:propertyupdate>',
      );
      expect(escaped.statusCode, 207);
      expect(
        (await client.readCalendar(created.href)).name,
        isStalwart ? 'Planning & review' : 'Planning &amp; review',
      );
    },
  );

  test('creates an empty calendar with MKCALENDAR and discovers it', () async {
    const name = 'Nový pracovní kalendář';
    final methods = <String>[];
    final tracked = InterceptedClient(httpClient, (request) async {
      methods.add(request.method);
      if (request.method == 'MKCALENDAR') {
        expect(request.headers['If-None-Match'], '*');
        fixture.written.add(request.url);
      }
    });
    final managed = connect(tracked);
    final calendar = await managed.createCalendar(name);
    expect(calendar.name, name);
    expect(calendar.readOnly, isFalse);
    expect(methods, containsAllInOrder(['PROPFIND', 'MKCALENDAR', 'PROPFIND']));
    expect((await client.listEtags(calendar.href)).items, isEmpty);
    await sync.run();
    expect(
      (await cache.calendars())
          .where((item) => item.href == calendar.href)
          .single
          .name,
      name,
    );
    await cache.setVisible(calendar.href, false);
    await sync.run();
    expect(
      (await cache.calendars())
          .where((item) => item.href == calendar.href)
          .single
          .visible,
      isFalse,
    );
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
      final other = connect(httpClient, url: address);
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
    'recovers from an invalid sync token',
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
    skip: isStalwart
        ? 'Stalwart accepts invalid sync tokens and can omit deletions.'
        : false,
  );

  test(
    'matches server expansion for zoned, UTC, floating and all-day rules',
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
              date.allDay || isStalwart && title == 'date',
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
  List<CalendarEvent> occurrences(CalendarSnapshot snapshot, String prefix) =>
      EventIndex(snapshot, prague)
          .between(DateTime.utc(2026, 3, 20), DateTime.utc(2026, 4, 18))
          .where((event) => event.title.startsWith(prefix))
          .toList();

  Future<void> compareExpansion(String prefix) async {
    final actual = occurrences(await cache.snapshot(), prefix);
    final explicit = <(String, DateTime, bool)>[];
    final oracle = <(String, DateTime, bool)>[];
    for (final calendar in [personal, work]) {
      final response = await fixture.request(
        'REPORT',
        calendar,
        body: """
<C:calendar-query xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">
<D:prop><C:calendar-data><C:expand start="20260319T230000Z" end="20260417T220000Z"/></C:calendar-data></D:prop>
<C:filter><C:comp-filter name="VCALENDAR"><C:comp-filter name="VEVENT">
<C:time-range start="20260319T230000Z" end="20260417T220000Z"/>
</C:comp-filter></C:comp-filter></C:filter></C:calendar-query>""",
      );
      expect(response.statusCode, 207, reason: response.body);
      for (final entry in DavMultiStatus.parse(
        utf8.decode(response.bodyBytes),
      ).entries) {
        final data = entry.property(caldav, 'calendar-data')?.innerText;
        if (data == null) continue;
        final href = calendar.resolve(entry.href);
        final stored = await client.getResource(calendar, href);
        if (stored == null) continue;
        final overrides = <DateTime>{};
        final resourceOverrides = <(String, DateTime, bool)>[];
        final root = stored.parse().calendars.single;
        final zones = CalendarZones(root);
        for (final node in root.components('VEVENT')) {
          final id = node.property('RECURRENCE-ID');
          final title = node.property('SUMMARY')?.text ?? '';
          if (id == null || !title.startsWith(prefix)) continue;
          overrides.add(zones.date(id, prague).instant()!);
          final start = zones.date(node.property('DTSTART')!, prague);
          resourceOverrides.add((title, start.instant()!, start.allDay));
        }
        final expanded = IcalDocument.parse(data).calendars.single;
        final expandedZones = CalendarZones(expanded);
        final master = invitationMaster(root);
        final allDay = zones.date(master.property('DTSTART')!, prague).allDay;
        explicit.addAll(resourceOverrides);
        for (final event in expanded.components('VEVENT')) {
          final title = event.property('SUMMARY')?.text ?? '';
          if (!title.startsWith(prefix)) continue;
          final start = expandedZones.date(event.property('DTSTART')!, prague);
          // DAViCal Go leaves explicit overrides out of the expansion. Stalwart
          // includes them and can return an all-day occurrence as UTC midnight.
          final occurrence = (
            title,
            start.instant()!,
            isStalwart ? allDay : start.allDay,
          );
          if (overrides.contains(start.instant()) ||
              isStalwart && resourceOverrides.contains(occurrence)) {
            continue;
          }
          oracle.add(occurrence);
        }
      }
    }
    expect(
      actual.map((event) => (event.title, event.start.toUtc(), event.allDay)),
      unorderedEquals([...oracle, ...explicit]),
    );
  }

  EventDraft changed(
    EventDraft before, {
    String? title,
    Duration? move,
    Uri? calendar,
    List<EventAlarm>? alarms,
  }) {
    final times = before.times;
    return EventDraft(
      calendar: calendar ?? before.calendar,
      times: move == null
          ? times
          : EventTimes(
              times.start.add(move),
              times.end.add(move),
              allDay: times.allDay,
              tzid: times.tzid,
              utc: times.utc,
            ),
      title: title ?? before.title,
      notes: before.notes,
      location: before.location,
      rule: before.rule,
      alarms: alarms ?? before.alarms,
    );
  }

  Future<void> track(String prefix) async {
    for (final event in occurrences(await cache.snapshot(), prefix)) {
      fixture.written.add(event.source!.resource.href);
    }
  }

  for (final allDay in [false, true]) {
    test(
      'create, move, edit and delete a ${allDay ? 'date' : 'zoned'} event with a reminder',
      () async {
        await sync.run();
        final writer = EventWriter(cache, client, prague);
        final start = DateTime.utc(2026, 3, 28, allDay ? 0 : 9);
        await writer.create(
          EventDraft(
            calendar: personal,
            times: EventTimes(
              start,
              start.add(Duration(hours: allDay ? 24 : 1)),
              allDay: allDay,
              tzid: allDay ? null : prague.name,
            ),
            title: 'Phase 2 single',
            alarms: [EventAlarm.before(Duration(hours: allDay ? 15 : 1))],
          ),
        );
        await track('Phase 2 single');
        var event = occurrences(
          await cache.snapshot(),
          'Phase 2 single',
        ).single;
        final href = event.source!.resource.href;
        expect(href.pathSegments.last, matches(r'^[0-9a-f-]{36}\.ics$'));
        expect(
          event.source!.master.property('UID')!.rawValue,
          href.pathSegments.last.split('.').first,
        );
        final original = event.source!.resource.raw;
        expect(original, contains('TRIGGER:-PT${allDay ? 15 : 1}H'));
        expect(original.contains('BEGIN:VTIMEZONE'), !allDay);
        await compareExpansion('Phase 2 single');

        var before = EventDraft.forEvent(event, prague);
        await writer.edit(
          event.source!,
          EventPatch(
            before,
            changed(
              before,
              title: 'Phase 2 single edited',
              move: const Duration(days: 1),
            ),
          ),
          EditScope.all,
        );
        event = occurrences(await cache.snapshot(), 'Phase 2 single').single;
        expect(event.source!.master.property('SEQUENCE')?.rawValue, '1');
        expect(
          event.source!.master.components('VALARM').single.serialize(),
          before.alarms.single.original!.serialize(),
        );
        await compareExpansion('Phase 2 single');

        before = EventDraft.forEvent(event, prague);
        await writer.edit(
          event.source!,
          EventPatch(before, changed(before, calendar: work)),
          EditScope.all,
        );
        fixture.written.remove(href);
        await track('Phase 2 single');
        event = occurrences(await cache.snapshot(), 'Phase 2 single').single;
        expect(event.calendar.href, work);
        expect(await client.getResource(personal, href), isNull);
        await writer.edit(event.source!, null, EditScope.all);
        expect(occurrences(await cache.snapshot(), 'Phase 2 single'), isEmpty);
        await compareExpansion('Phase 2 single');
      },
    );
  }

  test(
    'creates new recurring date and zoned events that expand across DST',
    () async {
      final options = await fixture.request('OPTIONS', personal);
      expect(options.statusCode, 200);
      expect(options.headers['dav'], contains('calendar-access'));
      if (!isStalwart) {
        expect(options.headers['dav'], isNot(contains('calendar-no-timezone')));
      }
      await sync.run();
      final writer = EventWriter(cache, client, prague);
      for (final allDay in [false, true]) {
        final start = DateTime.utc(2026, 3, 28, allDay ? 0 : 9);
        await writer.create(
          EventDraft(
            calendar: personal,
            times: EventTimes(
              start,
              start.add(Duration(hours: allDay ? 24 : 1)),
              allDay: allDay,
              tzid: allDay ? null : prague.name,
            ),
            title: 'Phase 2 new recurrence ${allDay ? 'date' : 'zoned'}',
            rule: 'FREQ=DAILY;COUNT=4',
            alarms: [const EventAlarm.before(Duration(hours: 15))],
          ),
        );
        await track('Phase 2 new recurrence');
      }
      final actual = occurrences(
        await cache.snapshot(),
        'Phase 2 new recurrence',
      );
      expect(actual, hasLength(8));
      expect(
        actual.where((event) => !event.allDay).map((event) => event.start.hour),
        everyElement(9),
      );
      await compareExpansion('Phase 2 new recurrence');
    },
  );

  test(
    'a split rolls back its prepared branch before retrying a 412',
    () async {
      final original = vcalendar(
        vevent('phase2-split-race', [
          'SUMMARY:Phase 2 split race',
          'DTSTART;VALUE=DATE:20260324',
          'RRULE:FREQ=DAILY;COUNT=7',
          'X-BASE:preserved',
        ]),
      );
      final href = await fixture.put(personal, 'phase2-split-race', original);
      await sync.run();
      final pivot = occurrences(
        await cache.snapshot(),
        'Phase 2 split race',
      )[2];
      final before = EventDraft.forEvent(pivot, prague);
      final requests = <(String, Uri)>[];
      var sourcePuts = 0;
      final intercepted = InterceptedClient(httpClient, (request) async {
        if (request.method == 'PUT' || request.method == 'DELETE') {
          requests.add((request.method, request.url));
          if (request.url != href) fixture.written.add(request.url);
        }
        if (request.method == 'PUT' &&
            request.url == href &&
            sourcePuts++ == 0) {
          final result = await fixture.request(
            'PUT',
            href,
            body: original.replaceFirst(
              'X-BASE:preserved',
              'X-BASE:preserved\r\nX-REMOTE:kept',
            ),
          );
          expect(result.statusCode, 204, reason: result.body);
        }
      });
      final racing = EventWriter(cache, connect(intercepted), prague);
      await racing.edit(
        pivot.source!,
        EventPatch(before, changed(before, title: 'Phase 2 split race future')),
        EditScope.following,
      );
      final candidate = requests.first.$2;
      expect(candidate, isNot(href));
      expect(requests, [
        ('PUT', candidate),
        ('PUT', href),
        ('DELETE', candidate),
        ('PUT', candidate),
        ('PUT', href),
      ]);
      expect(
        (await client.getResource(personal, href))!.raw,
        contains('X-REMOTE:kept'),
      );
      expect(
        (await client.getResource(personal, candidate))!.raw,
        contains('X-REMOTE:kept'),
      );
      await compareExpansion('Phase 2 split race');
    },
  );

  test(
    'conditional DELETE keeps a concurrent change until overwrite is confirmed',
    () async {
      final original = vcalendar(
        vevent('phase2-delete-race', [
          'SUMMARY:Phase 2 delete race',
          'DTSTART;VALUE=DATE:20260324',
        ]),
      );
      final href = await fixture.put(personal, 'phase2-delete-race', original);
      await sync.run();
      final event = occurrences(
        await cache.snapshot(),
        'Phase 2 delete race',
      ).single;
      var deletes = 0;
      final intercepted = InterceptedClient(httpClient, (request) async {
        if (request.method != 'DELETE') return;
        expect(request.headers['If-Match'], matches(r'^"[^"]+"$'));
        expect(request.headers['Schedule-Reply'], 'F');
        if (deletes++ != 0) return;
        final result = await fixture.request(
          'PUT',
          href,
          body: original.replaceFirst('SUMMARY:', 'X-REMOTE:kept\r\nSUMMARY:'),
        );
        expect(result.statusCode, 204, reason: result.body);
      });
      final racing = EventWriter(cache, connect(intercepted), prague);
      await expectLater(
        racing.edit(event.source!, null, EditScope.all),
        throwsA(isA<ResourceConflict>()),
      );
      expect(deletes, 1);
      expect(
        (await client.getResource(personal, href))!.raw,
        contains('X-REMOTE:kept'),
      );
      await racing.edit(event.source!, null, EditScope.all, overwrite: true);
      expect(deletes, 2);
      expect(await client.getResource(personal, href), isNull);
    },
  );

  test('imports new resources and exports the calendar with its overrides and alarms', () async {
    final original = vcalendar(
      vevent('import-master', [
        'SUMMARY:Existing UID',
        'DTSTART:20260323T090000Z',
      ]),
    );
    final existing = await fixture.put(personal, 'phase3-original', original);
    await sync.run();
    final data = vcalendar([
      'METHOD:PUBLISH',
      ...vevent('import-master', [
        'SUMMARY:Phase 3 imported series',
        'DTSTART:20260324T090000Z',
        'DURATION:PT1H',
        'RRULE:FREQ=WEEKLY;COUNT=3',
        'X-MOZ-GENERATION:2',
      ]),
      ...vevent('import-master', [
        'RECURRENCE-ID:20260331T090000Z',
        'DTSTART:20260331T093000Z',
        'DURATION:PT1H',
        'SUMMARY:Phase 3 imported override',
        'BEGIN:VALARM',
        'ACTION:DISPLAY',
        'TRIGGER:-PT15M',
        'DESCRIPTION:Reminder',
        'X-KASHCAL-ALARM:keep',
        'END:VALARM',
      ]),
      ...vevent('import-personal', [
        'SUMMARY:Phase 3 imported one-off',
        'DTSTART;VALUE=DATE:20260401',
      ]),
    ]);
    final methods = <String>[];
    final tracked = InterceptedClient(httpClient, (request) async {
      if (request.method == 'PUT') {
        expect(request.headers['If-None-Match'], '*');
        expect(request.headers['If-Match'], isNull);
        expect(request.url, isNot(existing));
        fixture.written.add(request.url);
      }
      methods.add(request.method);
    });
    final writer = EventWriter(cache, connect(tracked), prague);
    expect(
      await writer.importFile(
        personal,
        utf8.encode(data),
        chooseCollision: (_) async => ImportChoice.keepBoth,
      ),
      2,
    );
    expect(methods.where((method) => method == 'PUT'), hasLength(2));
    expect(
      methods,
      containsAllInOrder(['REPORT', 'GET', 'PUT', 'GET', 'REPORT', 'PUT']),
    );
    expect(await client.findEvent(personal, 'import-personal'), isNotNull);
    expect((await client.getResource(personal, existing))?.raw, original);
    final stored = (await cache.snapshot()).resources.where(
      (item) => item.calendar == personal,
    );
    final export = IcalDocument.parse(calendarExport(stored));
    final events = export.calendars.single.components('VEVENT');
    final series = events.singleWhere(
      (event) => event.property('SUMMARY')?.text == 'Phase 3 imported series',
    );
    final exception = events.singleWhere(
      (event) => event.property('RECURRENCE-ID') != null,
    );
    expect(series.property('UID')?.rawValue, isNot('import-master'));
    expect(series.property('X-MOZ-GENERATION')?.rawValue, '2');
    expect(
      exception.property('UID')?.rawValue,
      series.property('UID')?.rawValue,
    );
    expect(
      exception
          .components('VALARM')
          .single
          .property('X-KASHCAL-ALARM')
          ?.rawValue,
      'keep',
    );
    expect(export.calendars.single.property('METHOD'), isNull);
    await compareExpansion('Phase 3 imported');
  });

  test('moves a weekly rule and attached overrides in place from the first occurrence', () async {
    const uid = 'phase3-weekly';
    const prefix = 'Phase 3 weekly';
    final series = vcalendar([
      ...vevent(uid, [
        'SUMMARY:$prefix',
        'DTSTART:20260323T090000Z',
        'DTEND:20260323T100000Z',
        'RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=4',
        'X-MOZ-GENERATION:7',
      ]),
      ...vevent(uid, [
        'RECURRENCE-ID:20260330T090000Z',
        'DTSTART:20260330T090000Z',
        'DTEND:20260330T100000Z',
        'SUMMARY:$prefix renamed occurrence',
        'BEGIN:VALARM',
        'ACTION:DISPLAY',
        'TRIGGER:-PT30M',
        'DESCRIPTION:Reminder',
        'X-KASHCAL-ALARM:keep',
        'END:VALARM',
      ]),
      ...vevent(uid, [
        'RECURRENCE-ID:20260406T090000Z',
        'DTSTART:20260406T120000Z',
        'DTEND:20260406T130000Z',
        'SUMMARY:$prefix moved occurrence',
      ]),
    ]);
    final href = await fixture.put(personal, uid, series);
    await sync.run();
    final event = occurrences(await cache.snapshot(), prefix).first;
    final draft = EventDraft.forEvent(event, prague);
    final operations = <String>[];
    final tracked = InterceptedClient(httpClient, (request) async {
      if (request.method == 'PUT' || request.method == 'DELETE') {
        expect(request.url, href);
        expect(request.headers['If-Match'], isNotEmpty);
        expect(request.headers['If-None-Match'], isNull);
        operations.add(request.method);
      }
    });
    final writer = EventWriter(cache, connect(tracked), prague);
    await writer.edit(
      event.source!,
      EventPatch(draft, changed(draft, move: const Duration(days: 1))),
      EditScope.following,
    );
    expect(operations, ['PUT']);
    final root = (await client.getResource(
      personal,
      href,
    ))!.parse().calendars.single;
    final events = root.components('VEVENT').toList();
    expect(
      events.map((event) => event.property('UID')?.rawValue),
      everyElement(uid),
    );
    expect(
      events[0].property('RRULE')?.rawValue.split(';'),
      unorderedEquals(['FREQ=WEEKLY', 'BYDAY=TU', 'COUNT=4']),
    );
    expect(events[0].property('X-MOZ-GENERATION')?.rawValue, '7');
    expect(events[1].property('RECURRENCE-ID')?.rawValue, '20260331T090000Z');
    expect(events[1].property('DTSTART')?.rawValue, '20260331T090000Z');
    expect(events[1].property('DTEND')?.rawValue, '20260331T100000Z');
    expect(
      events[1]
          .components('VALARM')
          .single
          .property('X-KASHCAL-ALARM')
          ?.rawValue,
      'keep',
    );
    expect(events[2].property('RECURRENCE-ID')?.rawValue, '20260407T090000Z');
    expect(events[2].property('DTSTART')?.rawValue, '20260406T120000Z');
    expect(events[2].property('DTEND')?.rawValue, '20260406T130000Z');
    await compareExpansion(prefix);
  });

  for (final scope in EditScope.values) {
    for (final allDay in [false, true]) {
      test(
        'edits and deletes ${scope.name} in a ${allDay ? 'date' : 'zoned'} recurring series',
        () async {
          final writer = EventWriter(cache, client, prague);
          await sync.run();
          final day = allDay ? ';VALUE=DATE' : ';TZID=Europe/Prague';
          String time(int date, [String hour = '093000']) =>
              '202603$date${allDay ? '' : 'T$hour'}';
          final seeded = vcalendar([
            ...vevent('phase2-series', [
              'DTSTART$day:${time(26)}',
              'DURATION:${allDay ? 'P1D' : 'PT1H'}',
              'SUMMARY:Phase 2 series',
              'RRULE:FREQ=DAILY;COUNT=9',
              'EXDATE$day:${time(27)},${time(30)}',
              'X-MOZ-GENERATION:7',
              'X-KASHCAL-EXAMPLE:Keep',
              'ORGANIZER;CN=Host:mailto:host@example.invalid',
              'ATTENDEE;CN=Guest:mailto:guest@example.invalid',
              'BEGIN:VALARM',
              'ACTION:AUDIO',
              'TRIGGER;RELATED=END:-PT9M',
              'X-WR-ALARMUID:retain',
              'END:VALARM',
            ]),
            ...vevent('phase2-series', [
              'RECURRENCE-ID$day:${time(31)}',
              'DTSTART$day:${time(31, '103000')}',
              'DURATION:${allDay ? 'P1D' : 'PT1H'}',
              'SUMMARY:Phase 2 series carried override',
              'X-GNOME-OVERRIDE:kept',
            ]),
          ]);
          final href = await fixture.put(personal, 'phase2-series', seeded);
          await sync.run();
          final series = occurrences(await cache.snapshot(), 'Phase 2 series');
          expect(series, hasLength(7));
          final pivot = series[2];
          expect(pivot.start.day, 29);
          final before = EventDraft.forEvent(pivot, prague);
          final shift = allDay || scope == EditScope.all
              ? null
              : const Duration(hours: 1);
          await writer.edit(
            pivot.source!,
            EventPatch(
              before,
              changed(
                before,
                title: 'Phase 2 series edited',
                move: shift,
                alarms: [
                  ...before.alarms,
                  const EventAlarm.before(Duration(minutes: 47)),
                ],
              ),
            ),
            scope,
          );
          await track('Phase 2 series');
          final edited = occurrences(await cache.snapshot(), 'Phase 2 series');
          expect(edited, hasLength(7));
          final latest = await cache.snapshot();
          final bodies = latest.resources
              .where(
                (item) =>
                    item.href == href ||
                    item.raw.contains('SUMMARY:Phase 2 series edited'),
              )
              .map((item) => item.raw)
              .join();
          expect(bodies, contains('X-MOZ-GENERATION:7'));
          expect(bodies, contains('TRIGGER;RELATED=END:-PT9M'));
          expect(bodies, contains('X-GNOME-OVERRIDE:kept'));
          expect(bodies, contains('TRIGGER:-PT47M'));
          expect(
            bodies,
            contains('ATTENDEE;CN=Guest:mailto:guest@example.invalid'),
          );
          expect(bodies, isNot(contains('RANGE=THISANDFUTURE')));
          await compareExpansion('Phase 2 series');
          final chosen = edited.firstWhere(
            (event) =>
                event.title == 'Phase 2 series edited' && event.start.day == 29,
          );
          await writer.edit(chosen.source!, null, scope);
          final remaining = occurrences(
            await cache.snapshot(),
            'Phase 2 series',
          );
          expect(remaining.length, switch (scope) {
            EditScope.all => 0,
            EditScope.following => 2,
            EditScope.only => 6,
          });
          await compareExpansion('Phase 2 series');
        },
      );
    }
  }

  for (final sameProperty in [false, true]) {
    test(
      'conditional PUT races a raw HTTP edit with ${sameProperty ? 'overlapping' : 'independent'} changes',
      () async {
        final original = calendarObject('Phase 2 conflict');
        final href = await fixture.put(personal, 'phase2-conflict', original);
        await sync.run();
        final event = await eventOn(
          cache,
          DateTime.utc(2026, 6, 1),
          (event) => event.source!.resource.href == href,
          zone: prague,
          days: 2,
        );
        final originalDraft = EventDraft.forEvent(event, prague);
        final patch = EventPatch(
          originalDraft,
          changed(originalDraft, title: 'Phase 2 local change'),
        );
        var puts = 0;
        final intercepted = InterceptedClient(httpClient, (request) async {
          if (request.method != 'PUT') return;
          expect(request.url, href);
          expect(request.headers['If-Match'], matches(r'^"[^"]+"$'));
          if (puts++ != 0) return;
          final remote = sameProperty
              ? original.replaceFirst(
                  'SUMMARY:Phase 2 conflict',
                  'SUMMARY:Phase 2 remote change',
                )
              : original.replaceFirst(
                  'SUMMARY:Phase 2 conflict',
                  'SUMMARY:Phase 2 conflict\r\nX-REMOTE:retained',
                );
          final result = await fixture.request('PUT', href, body: remote);
          expect(result.statusCode, 204, reason: result.body);
        });
        final racing = connect(intercepted);
        final writer = EventWriter(cache, racing, prague);
        if (sameProperty) {
          await expectLater(
            writer.edit(event.source!, patch, EditScope.all),
            throwsA(isA<ResourceConflict>()),
          );
          expect(puts, 1);
          expect(
            (await client.getResource(personal, href))!.raw,
            contains('SUMMARY:Phase 2 remote change'),
          );
          await writer.edit(
            event.source!,
            patch,
            EditScope.all,
            overwrite: true,
          );
        } else {
          await writer.edit(event.source!, patch, EditScope.all);
          expect(
            (await client.getResource(personal, href))!.raw,
            contains('X-REMOTE:retained'),
          );
        }
        expect(puts, 2);
        expect(
          (await client.getResource(personal, href))!.raw,
          contains('SUMMARY:Phase 2 local change'),
        );
      },
    );
  }
}
