import 'dart:async';
import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_file.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;
import 'package:xml/xml.dart';

import 'support/medication.dart';

final _calendar = CalendarInfo(
  href: Uri.parse('https://fixture.invalid/meetings/'),
  name: 'Meetings',
  readOnly: false,
);
final _other = CalendarInfo(
  href: _calendar.href.resolve('../other/'),
  name: 'Other',
  readOnly: false,
);
final _href = _calendar.href.resolve('meeting.ics');
final _day = DateTime.utc(2026, 12, 1);
const _host = 'ORGANIZER:mailto:organizer@example.invalid';
const _guest = 'ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:me@example.invalid';

String _ics({bool meeting = false, bool recurring = false, String? method}) => [
  'BEGIN:VCALENDAR',
  'VERSION:2.0',
  'PRODID:-//Fixture//EN',
  if (method != null) 'METHOD:$method',
  'BEGIN:VEVENT',
  'UID:test-meeting',
  'DTSTAMP:20261101T100000Z',
  'DTSTART:20261201T100000Z',
  'DURATION:PT1H',
  'SEQUENCE:1',
  'SUMMARY:Before',
  'LOCATION:Room A',
  if (recurring) 'RRULE:FREQ=DAILY;COUNT=5',
  if (meeting) ...[_host, _guest],
  'END:VEVENT',
  'END:VCALENDAR',
  '',
].join('\r\n');

CalendarResource _resource(String raw, [String etag = '"1"']) =>
    CalendarResource(
      calendar: _calendar.href,
      href: _href,
      etag: etag,
      raw: raw,
    );

CalendarEvent _event(String raw, [DateTime? day]) {
  final first = day ?? _day;
  return EventIndex(
    CalendarSnapshot([_calendar], [_resource(raw)]),
    tz.UTC,
  ).between(first, first.add(const Duration(days: 1))).single;
}

EventPatch _move(CalendarEvent event, {Uri? calendar, int hours = 0}) {
  final before = EventDraft.forEvent(event, tz.UTC);
  final delta = Duration(hours: hours);
  return EventPatch(
    before,
    EventDraft(
      calendar: calendar ?? before.calendar,
      title: before.title,
      location: before.location,
      times: EventTimes(
        before.times.start.add(delta),
        before.times.end.add(delta),
        allDay: false,
        utc: true,
      ),
    ),
  );
}

class _Server {
  _Server(String raw) {
    live[_href] = (raw, '"1"');
  }

  final live = <Uri, (String, String)>{};
  final mutations = <String>[];
  var _version = 2;
  http.Response? Function(http.Request)? intercept;
  String? Function(Uri)? getEtag;
  String Function(String)? normalize;

  static Future<_Server> withCache(String raw) async {
    final server = _Server(raw);
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    await cache.saveCalendars([_calendar, _other]);
    server.writer = EventWriter(cache, server.client, tz.UTC);
    return server;
  }

  late final EventWriter writer;
  late final client = CalDavClient(
    MockClient((request) async {
      final url = request.url;
      final stored = live[url];
      if (intercept?.call(request) case final reply?) return reply;
      switch (request.method) {
        case 'GET':
          expect(request.headers['accept-encoding'], 'identity');
          return stored == null
              ? http.Response('', 404)
              : http.Response.bytes(
                  utf8.encode(stored.$1),
                  200,
                  headers: {'etag': getEtag?.call(url) ?? stored.$2},
                );
        case 'PROPFIND':
          expect(request.headers['depth'], '0');
          if (stored == null) return http.Response('', 404);
          return _multistatus(url, stored.$2);
        case 'REPORT':
          final current = live[_href];
          if (current == null) {
            return http.Response('<D:multistatus xmlns:D="DAV:"/>', 207);
          }
          return _multistatus(
            _href,
            current.$2,
            raw: request.body.contains('calendar-multiget') ? current.$1 : null,
          );
        case 'PUT':
        case 'DELETE':
          mutations.add('${request.method} $url');
          if (stored != null
              ? request.headers['if-match'] != stored.$2
              : request.headers['if-none-match'] != '*') {
            return http.Response('', 412);
          }
          if (request.method == 'DELETE') {
            live.remove(url);
            return http.Response('', 204);
          }
          final tag = '"${++_version}"';
          live[url] = (normalize?.call(request.body) ?? request.body, tag);
          return http.Response(
            '',
            stored == null ? 201 : 204,
            headers: {'etag': tag},
          );
      }
      throw StateError(request.method);
    }),
    Account(secretKey: 'unused', url: _calendar.href, username: 'fixture'),
    'fixture',
  );

  void remote(String raw) => live[_href] = (raw, '"remote"');

  static http.Response _multistatus(Uri uri, String tag, {String? raw}) {
    final xml = XmlBuilder();
    xml.element(
      'D:multistatus',
      namespaces: {'DAV:': 'D', caldav: 'C'},
      nest: () {
        xml.element(
          'D:response',
          nest: () {
            xml.element('D:href', nest: uri.path);
            xml.element(
              'D:propstat',
              nest: () {
                xml.element(
                  'D:prop',
                  nest: () {
                    xml.element('D:getetag', nest: tag);
                    if (raw != null) xml.element('C:calendar-data', nest: raw);
                  },
                );
                xml.element('D:status', nest: 'HTTP/1.1 200 OK');
              },
            );
          },
        );
      },
    );
    return http.Response(xml.buildDocument().toXmlString(), 207);
  }
}

Future<(_Server, EventWriter, CalendarEvent)> _doseWriter() async {
  final plan = isoprinosin();
  final target = medicationResources(medicationChange(plan)).first;
  final server = await _Server.withCache('');
  final cache = server.writer.cache;
  server.live[target.href] = (target.raw, target.etag);
  await cache.saveCalendars([medicationCalendar]);
  await cache.applyWrite(medicationCalendar.href, {target.href: target});
  final writer = EventWriter(
    cache,
    server.client,
    plan.zone,
    now: () => medicationNow,
  );
  final event = EventIndex(
    await cache.snapshot(),
    plan.zone,
  ).between(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 3)).single;
  return (server, writer, event);
}

CalendarEvent _storedDose(CalendarResource resource, CalendarEvent event) =>
    EventIndex(
      CalendarSnapshot([medicationCalendar], [resource]),
      isoprinosin().zone,
    ).resourceEvent(event.source!.anchor)!;

String _ack(String raw, String stamp) => raw.replaceFirst(
  'BEGIN:VEVENT',
  'BEGIN:VEVENT\r\nX-MOZ-LASTACK:$stamp\r\n'
      'X-MOZ-SNOOZE-TIME-20261202T180000Z:$stamp\r\nX-MOZ-GENERATION:2',
);

void main() {
  setUpAll(zones.initializeTimeZones);

  test('undoing a series end restores the original resource bytes', () async {
    final raw = _ics(recurring: true).replaceFirst(
      'SUMMARY:Before\r\n',
      'SUMMARY:Vyzvednout léky\r\nX-EXAMPLE:Unchanged\r\n folded\r\n',
    );
    final server = await _Server.withCache(raw);
    final source = _event(raw, DateTime.utc(2026, 12, 3)).source!;
    final undo = await server.writer.endSeriesAfter(source);
    expect(undo, isNotNull);
    final truncated = server.live[_href]!.$1;
    expect(truncated, contains('RRULE:FREQ=DAILY;COUNT=3'));
    expect(truncated, contains('X-EXAMPLE:Unchanged\r\n folded\r\n'));
    expect(
      (await server.writer.cache.snapshot()).resources.single.raw,
      truncated,
    );

    await server.writer.undoEndSeries(undo!);
    expect(utf8.encode(server.live[_href]!.$1), source.resource.bytes);
    expect(
      (await server.writer.cache.snapshot()).resources.single.bytes,
      source.resource.bytes,
    );
    expect(server.mutations, ['PUT $_href', 'PUT $_href']);
  });

  test('ending at the last occurrence makes no request to write', () async {
    final raw = _ics(recurring: true);
    final server = await _Server.withCache(raw);
    final source = _event(raw, DateTime.utc(2026, 12, 5)).source!;
    expect(await server.writer.endSeriesAfter(source), isNull);
    expect(server.mutations, isEmpty);
    expect(server.live[_href]!.$1, raw);
  });

  test('ending a series refuses a concurrent schedule change', () async {
    final raw = _ics(recurring: true);
    final server = await _Server.withCache(raw);
    final remote = raw.replaceFirst('COUNT=5', 'COUNT=6');
    server.remote(remote);
    await expectLater(
      server.writer.endSeriesAfter(_event(raw).source!),
      throwsA(isA<ResourceConflict>()),
    );
    expect(server.mutations, isEmpty);
    expect((await server.writer.cache.snapshot()).resources.single.raw, remote);
  });

  test('ending a series keeps an unrelated outside edit', () async {
    final raw = _ics(recurring: true);
    for (final day in [1, 3]) {
      final server = await _Server.withCache(raw);
      server.remote(
        _ack(raw.replaceFirst('Room A', 'Room B'), '20261201T093000Z'),
      );
      final source = _event(raw, DateTime.utc(2026, 12, day)).source!;
      expect(await server.writer.endSeriesAfter(source), isNotNull);
      final written = server.live[_href]!.$1;
      expect(written, contains('RRULE:FREQ=DAILY;COUNT=$day'));
      expect(written, contains('LOCATION:Room B'));
      expect(written, contains('X-MOZ-LASTACK:20261201T093000Z'));
    }
  });

  test('ending a series refuses an outside edit of a deleted day', () async {
    final raw = _ics(recurring: true);
    final server = await _Server.withCache(raw);
    server.remote(
      raw.replaceFirst(
        'END:VCALENDAR',
        [
          'BEGIN:VEVENT',
          'UID:test-meeting',
          'DTSTAMP:20261101T100000Z',
          'RECURRENCE-ID:20261202T100000Z',
          'DTSTART:20261202T120000Z',
          'DURATION:PT1H',
          'SUMMARY:Moved',
          'END:VEVENT',
          'END:VCALENDAR',
        ].join('\r\n'),
      ),
    );
    await expectLater(
      server.writer.endSeriesAfter(_event(raw).source!),
      throwsA(isA<ResourceConflict>()),
    );
    expect(server.mutations, isEmpty);
  });

  test('series undo refuses an outside change and caches it', () async {
    final raw = _ics(recurring: true);
    final server = await _Server.withCache(raw);
    final undo = (await server.writer.endSeriesAfter(_event(raw).source!))!;
    final otherEdit = server.live[_href]!.$1.replaceFirst('Room A', 'Room B');
    server.remote(otherEdit);

    await expectLater(
      server.writer.undoEndSeries(undo),
      throwsA(isA<ResourceConflict>()),
    );
    expect(server.mutations, ['PUT $_href']);
    expect(server.live[_href]!.$1, otherEdit);
    expect(
      (await server.writer.cache.snapshot()).resources.single.raw,
      otherEdit,
    );
  });

  test('series undo accepts a restore whose reply was lost', () async {
    final raw = _ics(recurring: true);
    final server = await _Server.withCache(raw);
    final undo = (await server.writer.endSeriesAfter(_event(raw).source!))!;
    server.intercept = (request) {
      if (request.method != 'PUT') return null;
      server.remote(request.body);
      throw http.ClientException('connection reset');
    };
    await expectLater(
      server.writer.undoEndSeries(undo),
      throwsA(isA<PartialCalendarWrite>()),
    );
    server.intercept = null;

    await server.writer.undoEndSeries(undo);
    expect(server.mutations, ['PUT $_href']);
    expect(server.live[_href]!.$1, raw);
    expect((await server.writer.cache.snapshot()).resources.single.raw, raw);
  });

  test(
    'series undo uses the PUT validator when readback sees an outside edit',
    () async {
      final raw = _ics(recurring: true);
      final server = await _Server.withCache(raw);
      server.intercept = (request) {
        if (request.method != 'GET' ||
            server.mutations.length != 1 ||
            server.live[_href]!.$2 == '"remote"') {
          return null;
        }
        server.remote(server.live[_href]!.$1.replaceFirst('Room A', 'Room B'));
        return http.Response.bytes(
          utf8.encode(server.live[_href]!.$1),
          200,
          headers: {'etag': '"remote"'},
        );
      };
      final undo = (await server.writer.endSeriesAfter(_event(raw).source!))!;
      expect(
        (await server.writer.cache.snapshot()).resources.single.raw,
        contains('LOCATION:Room B'),
      );
      await expectLater(
        server.writer.undoEndSeries(undo),
        throwsA(isA<ResourceConflict>()),
      );
      expect(server.mutations, ['PUT $_href']);
      expect(server.live[_href]!.$1, contains('LOCATION:Room B'));
    },
  );

  test(
    'medication updates keep past occurrences and other plans intact',
    () async {
      final server = await _Server.withCache(_ics());
      final plan = isoprinosin(contacts: true);
      final original = medicationChange(plan, calendar: _calendar.href);
      final independent = medicationChange(
        isoprinosin(),
        calendar: _calendar.href,
        id: 'independent',
      );
      server.normalize = (raw) => raw.replaceFirst(
        'END:VEVENT',
        'X-OTHER-CLIENT:retained\r\nEND:VEVENT',
      );
      await server.writer.saveMedication(original);
      server.normalize = null;
      await server.writer.saveMedication(independent);

      Future<MedicationHistory> history() async => MedicationHistory.find(
        await server.writer.cache.snapshot(),
        original.state.id,
      )!;
      final before = await history();
      final cutoff = plan.instant(DateTime.utc(2026, 12, 3, 10))!;
      final after = medicationChange(
        isoprinosin(contacts: true, skips: [DateTime.utc(2026, 12, 4)]),
        calendar: _other.href,
        history: before,
        cutoff: cutoff,
      );
      await server.writer.saveMedication(after);
      await server.writer.cache.setVisible(_other.href, false);
      final current = await history();
      expect(current.state.revision, 2);
      expect(current.calendar, _other.href);
      expect(current.usageBefore(cutoff).units, {0: 4});
      expect(
        current.records.where(
          (record) => record.resource.calendar == _calendar.href,
        ),
        hasLength(2),
      );
      for (final record in current.records.where(
        (item) => item.resource.calendar == _calendar.href,
      )) {
        expect(record.master.property('RRULE')?.rawValue, 'FREQ=DAILY;COUNT=1');
        expect(record.master.property('X-OTHER-CLIENT')?.rawValue, 'retained');
        expect(
          record.master
              .components('VALARM')
              .single
              .property('TRIGGER')
              ?.rawValue,
          'PT0S',
        );
      }

      final stop = plan.instant(DateTime.utc(2026, 12, 5, 9, 15))!;
      final units = current.usageBefore(stop).units;
      await server.writer.saveMedication(
        medicationChange(
          current.state.plan,
          calendar: _other.href,
          history: current,
          cutoff: stop,
          ended: true,
        ),
      );
      final ended = await history();
      expect(ended.state.ended, isTrue);
      expect(ended.state.call, isNull);
      expect(ended.usageBefore(DateTime.utc(2027)).units, units);
      expect(server.live[_href]?.$1, _ics());
      final other = MedicationHistory.find(
        await server.writer.cache.snapshot(),
        independent.state.id,
      )!;
      expect(other.state.revision, 1);
      expect(other.records, hasLength(7));
    },
  );

  test(
    'medication rolls back earlier writes if a later resource conflicts',
    () async {
      final server = await _Server.withCache(_ics());
      final plan = isoprinosin();
      final original = medicationChange(plan, calendar: _calendar.href);
      await server.writer.saveMedication(original);
      final before = server.live.map(
        (href, resource) => MapEntry(href, resource.$1),
      );
      final old = MedicationHistory.find(
        await server.writer.cache.snapshot(),
        original.state.id,
      )!;
      var inserts = 0;
      server.intercept = (request) {
        if (request.method == 'PUT' &&
            request.headers['if-none-match'] == '*' &&
            ++inserts == 2) {
          return http.Response('', 412);
        }
        return null;
      };
      final revised = medicationChange(
        plan,
        calendar: _calendar.href,
        history: old,
        cutoff: plan.instant(DateTime.utc(2026, 12, 3, 10)),
      );
      await expectLater(
        server.writer.saveMedication(revised),
        throwsA(isA<ResourceConflict>()),
      );
      expect(
        server.live.map((href, resource) => MapEntry(href, resource.$1)),
        before,
      );
      final restored = MedicationHistory.find(
        await server.writer.cache.snapshot(),
        original.state.id,
      )!;
      expect(restored.state.revision, 1);
      expect(restored.records, hasLength(original.drafts.length));
    },
  );

  test(
    'medication rejects a stale plan before changing any resource',
    () async {
      final server = await _Server.withCache(_ics());
      final plan = isoprinosin();
      final original = medicationChange(plan, calendar: _calendar.href);
      await server.writer.saveMedication(original);
      final history = MedicationHistory.find(
        await server.writer.cache.snapshot(),
        original.state.id,
      )!;
      final changed = history.records.last.resource.href;
      server.live[changed] = (server.live[changed]!.$1, '"remote-update"');
      server.mutations.clear();
      await expectLater(
        server.writer.saveMedication(
          medicationChange(
            plan,
            calendar: _calendar.href,
            history: history,
            cutoff: DateTime.utc(2026, 12, 3, 10),
          ),
        ),
        throwsA(isA<ResourceConflict>()),
      );
      expect(server.mutations, isEmpty);
    },
  );

  test(
    'an uncertain medication create resumes with the same resources',
    () async {
      final server = await _Server.withCache(_ics());
      final change = medicationChange(
        isoprinosin(contacts: true),
        calendar: _calendar.href,
      );
      final attempted = <Uri>[];
      server.intercept = (request) {
        if (request.method == 'PUT' &&
            request.headers['if-none-match'] == '*') {
          attempted.add(request.url);
          if (attempted.length == 2) {
            server.live[request.url] = (request.body, '"timeout-after-commit"');
            throw http.ClientException('response lost');
          }
        }
        return null;
      };
      try {
        await server.writer.saveMedication(change);
        fail('Expected partial write');
      } on PartialCalendarWrite catch (error) {
        expect(error.planId, change.state.id);
        expect(error.present, unorderedEquals(attempted));
        expect(error.unconfirmed, isEmpty);
      }
      expect(await server.writer.cache.pendingMedicationWrites(), [
        (id: change.state.id, name: 'Isoprinosin (Anička)', needsRepair: false),
      ]);
      final original = attempted.toList();
      server.intercept = null;
      server.mutations.clear();
      final reopened = EventWriter(server.writer.cache, server.client, tz.UTC);
      await reopened.retryMedication(change.state.id);
      expect(await reopened.cache.pendingMedicationWrites(), isEmpty);
      expect(
        server.mutations,
        hasLength(change.drafts.length - original.length),
      );
      for (final href in original) {
        expect(server.live, contains(href));
        expect(server.mutations, isNot(contains('PUT $href')));
      }
      server.mutations.clear();
      await reopened.saveMedication(change);
      expect(server.mutations, isEmpty);
      expect(server.live, hasLength(change.drafts.length + 1));
    },
  );

  test(
    'a foreign edit ends retries and leaves the plan open for repair',
    () async {
      final server = await _Server.withCache(_ics());
      final original = medicationChange(
        isoprinosin(),
        calendar: _calendar.href,
      );
      final cache = server.writer.cache;
      var puts = 0;
      server.intercept = (request) {
        if (request.method == 'PUT' && ++puts == 3) {
          throw http.ClientException('response lost');
        }
        return null;
      };
      await expectLater(
        server.writer.saveMedication(original),
        throwsA(isA<PartialCalendarWrite>()),
      );

      server.intercept = null;
      final touched = server.live.keys.firstWhere((href) => href != _href);
      final remote = server.live[touched]!.$1.replaceFirst(
        'RRULE:FREQ=DAILY;',
        'EXDATE;TZID=Europe/Prague:20261202T190000\r\nRRULE:FREQ=DAILY;',
      );
      server.live[touched] = (remote, '"phone"');
      await expectLater(
        server.writer.retryMedication(original.state.id),
        throwsA(isA<MedicationRepairRequired>()),
      );
      expect(await cache.medicationWrite(original.state.id), isNull);
      final repair = (await cache.pendingMedicationWrites()).single;
      expect(repair.needsRepair, isTrue);
      final snapshot = await cache.snapshot();
      expect(
        snapshot.resources.singleWhere((r) => r.href == touched).raw,
        remote,
      );
      final history = MedicationHistory.find(snapshot, original.state.id)!;
      final change = medicationChange(
        history.state.plan,
        history: history,
        calendar: history.calendar,
        cutoff: DateTime.utc(2026, 12, 4),
      );

      server.intercept = (request) =>
          request.method == 'PUT' ? http.Response('', 409) : null;
      await expectLater(
        server.writer.saveMedication(change),
        throwsA(isA<DavFailure>()),
      );
      expect(
        (await cache.pendingMedicationWrites()).single.needsRepair,
        isTrue,
      );

      server.intercept = null;
      await server.writer.saveMedication(change);
      expect(await cache.pendingMedicationWrites(), isEmpty);
      expect(
        MedicationHistory.find(
          await cache.snapshot(),
          original.state.id,
        )!.state.revision,
        2,
      );
      expect(server.live[touched]?.$1, contains('EXDATE'));
    },
  );

  test('retry clears a repair marker when no plan resources survive', () async {
    final server = await _Server.withCache(_ics());
    final change = medicationChange(isoprinosin(), calendar: _calendar.href);
    final cache = server.writer.cache;
    var puts = 0;
    server.intercept = (request) {
      if (request.method == 'PUT' && ++puts == 2) {
        throw http.ClientException('response lost');
      }
      return null;
    };
    await expectLater(
      server.writer.saveMedication(change),
      throwsA(isA<PartialCalendarWrite>()),
    );
    server.intercept = null;
    final href = server.live.keys.singleWhere((href) => href != _href);
    server.live[href] = (_ics(), '"replaced"');
    await expectLater(
      server.writer.retryMedication(change.state.id),
      throwsA(
        isA<MedicationRepairRequired>().having(
          (error) => error.canReopen,
          'can reopen',
          false,
        ),
      ),
    );
    expect(await cache.pendingMedicationWrites(), isEmpty);
    expect(await cache.medicationWrite(change.state.id), isNull);
  });

  test('dropping a repair marker keeps a pending retry', () async {
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    await cache.beginMedicationWrite('repair', 'Isoprinosin', 'a', '[]');
    await cache.markMedicationRepair('repair', 'a');
    await cache.beginMedicationWrite('retry', 'Imunor', 'b', '[]');
    await cache.dropMedicationRepair('repair');
    await cache.dropMedicationRepair('retry');
    expect(await cache.pendingMedicationWrites(), [
      (id: 'retry', name: 'Imunor', needsRepair: false),
    ]);
  });

  test(
    'a dose moved across the pack boundary leaves earlier stock available',
    () async {
      final server = await _Server.withCache(_ics());
      final plan = isoprinosin(
        packs: const [
          MedicationPack(4, 1, [1140]),
          MedicationPack(4, 1, [1140]),
        ],
        callLead: 1,
      );
      final original = medicationChange(plan, calendar: _calendar.href);
      await server.writer.saveMedication(original);
      Future<EventIndex> index() async =>
          EventIndex(await server.writer.cache.snapshot(), plan.zone);
      final later = (await index())
          .between(DateTime.utc(2026, 12, 6), DateTime.utc(2026, 12, 7))
          .singleWhere((event) => event.title == 'Isoprinosin 1 tbl');
      final before = EventDraft.forEvent(later, plan.zone);
      final moved = DateTime.utc(2026, 12, 3, 6);
      await server.writer.edit(
        later.source!,
        EventPatch(
          before,
          before.withTimes(
            EventTimes(
              moved,
              moved.add(const Duration(minutes: 30)),
              allDay: false,
              tzid: plan.zone.name,
            ),
          ),
        ),
        EditScope.only,
      );
      final cutoff = plan.instant(DateTime.utc(2026, 12, 3, 12))!;
      final history = MedicationHistory.find(
        await server.writer.cache.snapshot(),
        original.state.id,
      )!;
      final usage = history.usageBefore(cutoff);
      expect(usage.units, {0: 1, 1: 1});
      expect(medicationStockAt(plan, usage), (pack: 0, hundredths: 300));
      final next = medicationChange(
        plan,
        history: history,
        calendar: history.calendar,
        cutoff: cutoff,
      );
      await server.writer.saveMedication(next);
      expect(next.state.last, DateTime.utc(2026, 12, 8, 19));
      expect(next.state.call, DateTime.utc(2026, 12, 7, 8));
      final events = (await index()).between(
        DateTime.utc(2026, 12, 2),
        DateTime.utc(2026, 12, 11),
      );
      expect(
        events.where((event) => event.title == 'Isoprinosin 1 tbl'),
        hasLength(8),
      );
      expect(
        events.where(
          (event) =>
              event.start.isAfter(cutoff) && event.title == 'Isoprinosin 1 tbl',
        ),
        hasLength(6),
      );
    },
  );

  for (final ended in [false, true]) {
    test(
      'an uncertain medication ${ended ? 'end' : 'change'} can finish after a late server write',
      () async {
        final server = await _Server.withCache(_ics());
        final plan = isoprinosin();
        final original = medicationChange(plan, calendar: _calendar.href);
        await server.writer.saveMedication(original);
        final history = MedicationHistory.find(
          await server.writer.cache.snapshot(),
          original.state.id,
        )!;
        final cutoff = plan.instant(DateTime.utc(2026, 12, 3, 10))!;
        final next = medicationChange(
          plan,
          calendar: _calendar.href,
          history: history,
          cutoff: cutoff,
          ended: ended,
        );
        Uri? lateHref;
        void Function()? complete;
        server.intercept = (request) {
          if (request.method == 'DELETE') {
            lateHref = request.url;
            complete = () => server.live.remove(request.url);
            throw http.ClientException('delete request still in flight');
          }
          return null;
        };
        try {
          await server.writer.saveMedication(next);
          fail('Expected partial write');
        } on PartialCalendarWrite catch (error) {
          expect(error.unconfirmed, contains(lateHref));
          expect(error.present, contains(lateHref));
        }
        complete!();
        server.mutations.clear();
        server.intercept = null;
        await server.writer.saveMedication(next);
        expect(server.mutations, isNot(contains('DELETE $lateHref')));
        final applied = MedicationHistory.find(
          await server.writer.cache.snapshot(),
          original.state.id,
        )!;
        expect(applied.state.revision, next.state.revision);
        expect(applied.state.ended, ended);
        expect(applied.usageBefore(cutoff).units, {0: 4});
        expect(await server.writer.cache.pendingMedicationWrites(), isEmpty);
      },
    );
  }

  test(
    'medication creation checks a 412 against the same deterministic series',
    () async {
      final server = await _Server.withCache(_ics());
      final change = medicationChange(isoprinosin(), calendar: _calendar.href);
      await server.writer.saveMedication(change);
      final original = Map.of(server.live);
      final secondCache = await CalendarCache.open(':memory:');
      addTearDown(secondCache.close);
      await secondCache.saveCalendars([_calendar]);
      await EventWriter(
        secondCache,
        server.client,
        tz.UTC,
      ).saveMedication(change);
      expect(server.live, original);
      expect(await secondCache.pendingMedicationWrites(), isEmpty);
      expect(
        (await secondCache.snapshot()).resources,
        hasLength(change.drafts.length),
      );
    },
  );

  test(
    'ending medication retains a dose that was moved to before the cutoff',
    () async {
      final server = await _Server.withCache(_ics());
      final plan = isoprinosin();
      final change = medicationChange(plan, calendar: _calendar.href);
      await server.writer.saveMedication(change);
      Future<List<CalendarEvent>> doses() async =>
          EventIndex(await server.writer.cache.snapshot(), plan.zone)
              .between(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 8))
              .where((event) => event.title.startsWith('Isoprinosin'))
              .toList();
      final original = (await doses()).singleWhere(
        (event) => event.start.day == 4 && event.start.hour == 7,
      );
      final beforeMove = EventDraft.forEvent(original, plan.zone);
      final times = beforeMove.times;
      const shift = Duration(hours: -20);
      await server.writer.edit(
        original.source!,
        EventPatch(
          beforeMove,
          beforeMove.withTimes(
            EventTimes(
              times.start.add(shift),
              times.end.add(shift),
              allDay: false,
              tzid: times.tzid,
            ),
          ),
        ),
        EditScope.only,
      );
      final cutoff = plan.instant(DateTime.utc(2026, 12, 3, 12))!;
      final before = (await doses())
          .where((event) => event.start.isBefore(cutoff))
          .map((event) => event.start)
          .toList();
      expect(before, hasLength(3));
      final history = MedicationHistory.find(
        await server.writer.cache.snapshot(),
        change.state.id,
      )!;
      await server.writer.saveMedication(MedicationChange.end(history, cutoff));
      expect((await doses()).map((event) => event.start), before);
    },
  );

  for (final split in [false, true]) {
    test(
      'an ambiguous source ${split ? 'PUT' : 'DELETE'} retains the destination and both hrefs',
      () async {
        final raw = _ics(recurring: split);
        final server = await _Server.withCache(raw);
        final selected = _event(raw, split ? DateTime.utc(2026, 12, 2) : _day);
        void Function()? lateCommit;
        server.intercept = (request) {
          if (request.url != _href ||
              request.method != (split ? 'PUT' : 'DELETE')) {
            return null;
          }
          lateCommit = () {
            if (split) {
              server.live[_href] = (request.body, '"late"');
            } else {
              server.live.remove(_href);
            }
          };
          throw http.ClientException('connection lost after dispatch');
        };
        await expectLater(
          server.writer.edit(
            selected.source!,
            _move(selected, calendar: _other.href),
            split ? EditScope.following : EditScope.all,
          ),
          throwsA(
            isA<PartialCalendarWrite>()
                .having((error) => error.source, 'source href', _href)
                .having(
                  (error) => error.destination?.path,
                  'destination path',
                  startsWith('/other/'),
                ),
          ),
        );
        lateCommit!();
        expect(server.live.keys.where((uri) => uri != _href), hasLength(1));
        expect(
          server.mutations.where((line) => line.startsWith('DELETE')),
          isEmpty,
        );
      },
    );
  }

  test(
    'refuses an edit scope the patch does not allow without writing',
    () async {
      final raw = _ics(recurring: true);
      final server = await _Server.withCache(raw);
      final event = _event(raw);
      final before = EventDraft.forEvent(event, tz.UTC);
      final birthday = EventPatch(
        before,
        EventDraft(
          calendar: before.calendar,
          times: before.times,
          title: before.title,
          location: before.location,
          rule: before.rule,
          kind: EventKind.birthday,
        ),
      );
      final moved = _move(event, calendar: _other.href);
      final weekly = EventPatch(
        before,
        EventDraft(
          calendar: before.calendar,
          times: before.times,
          title: before.title,
          location: before.location,
          rule: 'FREQ=WEEKLY;COUNT=5',
        ),
      );
      final allDay = EventPatch(
        before,
        EventDraft(
          calendar: before.calendar,
          times: EventTimes(
            DateTime.utc(2026, 12, 1),
            DateTime.utc(2026, 12, 2),
            allDay: true,
          ),
          title: before.title,
          location: before.location,
          rule: before.rule,
        ),
      );
      expect(birthday.scopes, {EditScope.all});
      expect(moved.scopes, {EditScope.following, EditScope.all});
      expect(weekly.scopes, {EditScope.following, EditScope.all});
      expect(allDay.scopes, {EditScope.all});
      for (final (patch, scope) in [
        (birthday, EditScope.only),
        (birthday, EditScope.following),
        (moved, EditScope.only),
        (weekly, EditScope.only),
        (allDay, EditScope.only),
        (allDay, EditScope.following),
      ]) {
        await expectLater(
          server.writer.edit(event.source!, patch, scope),
          throwsA(isA<UnsupportedEventEdit>()),
        );
      }
      expect(server.mutations, isEmpty);
    },
  );

  test('definitive rejection rolls back the unchanged destination', () async {
    final raw = _ics();
    final server = await _Server.withCache(raw);
    final event = _event(raw);
    server.intercept = (request) =>
        request.method == 'DELETE' && request.url == _href
        ? http.Response('', 403)
        : null;
    await expectLater(
      server.writer.edit(
        event.source!,
        _move(event, calendar: _other.href),
        EditScope.all,
      ),
      throwsA(isA<DavFailure>().having((error) => error.status, 'status', 403)),
    );
    expect(server.live.keys, [_href]);
  });

  for (final retry in [false, true]) {
    test(
      'whole-resource following deletion checks a remote edit ${retry ? 'after a 412' : 'before writing'}',
      () async {
        final raw = _ics(recurring: true);
        final server = await _Server.withCache(raw);
        final changed = raw.replaceFirst('Room A', 'Room B');
        if (retry) {
          server.intercept = (request) {
            if (request.method != 'DELETE') return null;
            server.remote(changed);
            server.intercept = null;
            return http.Response('', 412);
          };
        } else {
          server.remote(changed);
        }
        await expectLater(
          server.writer.edit(_event(raw).source!, null, EditScope.following),
          throwsA(isA<ResourceConflict>()),
        );
        expect(server.live[_href]?.$1, changed);
      },
    );
  }

  test('import applies only fields changed at the collision prompt', () async {
    final raw = _ics();
    final server = await _Server.withCache(raw);
    final incoming = raw
        .replaceFirst('SEQUENCE:1', 'SEQUENCE:2')
        .replaceFirst('SUMMARY:Before', 'SUMMARY:After');
    final updated = await server.writer.importFile(
      _calendar.href,
      utf8.encode(incoming),
      chooseCollision: (choice) async {
        expect(choice.canUpdate, isTrue);
        server.remote(raw.replaceFirst('Room A', 'Room B'));
        return ImportChoice.update;
      },
    );
    expect(updated, 1);
    expect(
      server.live[_href]?.$1,
      allOf(contains('SUMMARY:After'), contains('LOCATION:Room B')),
    );
  });

  for (final sameField in [false, true]) {
    test(
      'invitation update ${sameField ? 'asks when the title overlaps' : 'keeps a concurrent room edit'}',
      () async {
        final raw = _ics(meeting: true);
        final server = await _Server.withCache(raw);
        final incoming = _ics(meeting: true, method: 'REQUEST')
            .replaceFirst('SEQUENCE:1', 'SEQUENCE:2')
            .replaceFirst('SUMMARY:Before', 'SUMMARY:After');
        final message = fileInvitations(IcalDocument.parse(incoming)).single;
        final fresh = sameField
            ? raw.replaceFirst('SUMMARY:Before', 'SUMMARY:Remote')
            : raw.replaceFirst('Room A', 'Room B');
        server.remote(fresh);
        final write = server.writer.respond(
          message,
          InvitationAction.update,
          message.invitees({'me@example.invalid'}).single,
          _calendar.href,
          _resource(raw),
          const [],
        );
        if (sameField) {
          await expectLater(write, throwsA(isA<ResourceConflict>()));
          expect(server.live[_href]?.$1, fresh);
        } else {
          await write;
          expect(
            server.live[_href]?.$1,
            allOf(contains('SUMMARY:After'), contains('LOCATION:Room B')),
          );
        }
      },
    );
  }

  test('overwrite saves the requested time after a concurrent move', () async {
    final raw = _ics();
    final server = await _Server.withCache(raw);
    final selected = _event(raw);
    server.remote(
      raw.replaceFirst('DTSTART:20261201T100000Z', 'DTSTART:20261201T110000Z'),
    );
    final patch = _move(selected, hours: 2);
    await expectLater(
      server.writer.edit(selected.source!, patch, EditScope.all),
      throwsA(isA<ResourceConflict>()),
    );
    await server.writer.edit(
      selected.source!,
      patch,
      EditScope.all,
      overwrite: true,
    );
    expect(server.live[_href]?.$1, contains('DTSTART:20261201T120000Z'));
  });

  test(
    'a timed-out create that the server has not stored yet is uncertain',
    () async {
      final server = await _Server.withCache(_ics());
      server.intercept = (request) => request.method == 'PUT'
          ? throw TimeoutException('no response')
          : null;
      final draft = EventDraft(
        calendar: _calendar.href,
        title: 'New',
        times: EventTimes(
          _day,
          _day.add(const Duration(hours: 1)),
          allDay: false,
          utc: true,
        ),
      );
      await expectLater(
        server.writer.create(draft),
        throwsA(isA<PartialCalendarWrite>()),
      );
    },
  );

  test(
    'staged changes to one series rebase only onto this app\'s own writes',
    () async {
      final raw = _ics(recurring: true);
      final server = await _Server.withCache(raw);
      final history = WriteHistory();
      EventWriter writer() => EventWriter(
        server.writer.cache,
        server.client,
        tz.UTC,
        history: history,
      );
      CalendarEvent staged(int day) => _event(raw, DateTime.utc(2026, 12, day));
      final second = staged(2);
      final third = staged(3);
      final fourth = staged(4);

      await writer().edit(second.source!, null, EditScope.only);
      final before = EventDraft.forEvent(third, tz.UTC);
      final later = EventTimes(
        before.times.start.add(const Duration(hours: 1)),
        before.times.end.add(const Duration(hours: 1)),
        allDay: false,
        utc: true,
      );
      await writer().edit(
        third.source!,
        EventPatch(
          before,
          EventDraft(
            calendar: before.calendar,
            title: before.title,
            location: before.location,
            rule: before.rule,
            times: later,
          ),
        ),
        EditScope.only,
      );
      final saved = server.live[_href]!.$1;
      expect(saved, contains('EXDATE:20261202T100000Z'));
      expect(saved, contains('RECURRENCE-ID:20261203T100000Z'));
      expect(saved, contains('DTSTART:20261203T110000Z'));

      server.live[_href] = (
        saved.replaceFirst('COUNT=5', 'COUNT=4'),
        '"remote"',
      );
      await expectLater(
        writer().edit(fourth.source!, null, EditScope.only),
        throwsA(isA<ResourceConflict>()),
      );
    },
  );

  test(
    'rewritten GET validator uses an authoritative body and ETag pair',
    () async {
      final raw = _ics();
      final server = await _Server.withCache(raw);
      server.getEtag = (_) => 'W/"rewritten"';
      final selected = _event(raw);
      await server.writer.edit(
        selected.source!,
        _move(selected, hours: 2),
        EditScope.all,
      );
      expect(server.live[_href]?.$1, contains('DTSTART:20261201T120000Z'));
    },
  );

  test('time edits by an attendee preserve the organizer sequence', () async {
    final raw = _ics(meeting: true);
    final server = await _Server.withCache(raw);
    final selected = _event(raw);
    await server.writer.edit(
      selected.source!,
      _move(selected, hours: 1),
      EditScope.all,
    );
    expect(
      server.live[_href]?.$1,
      allOf(contains('DTSTART:20261201T110000Z'), contains('SEQUENCE:1')),
    );
  });

  for (final status in ['3.8', '1.0', '1.1', '1.2']) {
    test('instance delivery uses its own schedule-status $status', () async {
      final raw = _ics(meeting: true, recurring: true);
      final server = await _Server.withCache(raw);
      final selected = _event(raw, DateTime.utc(2026, 12, 2));
      final message = MeetingInvitation.fromEvent(selected, {
        'me@example.invalid',
      }, local: tz.UTC)!.atOccurrence(selected, tz.UTC);
      final attendee = message.invitees({'me@example.invalid'}).single;
      const organizer =
          'ORGANIZER;SCHEDULE-AGENT=CLIENT:mailto:organizer@example.invalid';
      server.normalize = (body) {
        final parts = body.split(organizer);
        expect(parts, hasLength(3));
        return '${parts[0]}${organizer.replaceFirst(":", ";SCHEDULE-STATUS=1.2:")}'
            '${parts[1]}${organizer.replaceFirst(":", ";SCHEDULE-STATUS=$status:")}${parts[2]}';
      };
      final response = await server.writer.respond(
        message,
        InvitationAction.accept,
        attendee,
        _calendar.href,
        _resource(raw),
        [],
      );
      expect(response.serverScheduled, status != '3.8');
      expect(response.serverFailure, status == '3.8' ? '3.8' : null);
    });
  }
  test(
    'dose PUT retries after 412 and uses the fresh Thunderbird master',
    () async {
      final (server, writer, event) = await _doseWriter();
      final source = event.source!;
      final href = source.resource.href;
      final fresh = _ack(source.resource.raw, '20261202T175959Z')
          .replaceFirst('SUMMARY:Isoprinosin', 'SUMMARY:Updated Isoprinosin')
          .replaceFirst('TRIGGER:PT0S', 'TRIGGER:-PT5M');
      var attempts = 0;
      server.intercept = (request) {
        if (request.method == 'PUT' && ++attempts == 1) {
          server.live[href] = (fresh, '"remote"');
          return http.Response('', 412);
        }
        return null;
      };
      final undo = (await writer.setMedicationDoseTaken(source, true))!;
      expect(attempts, 2);
      final saved = _storedDose(undo.saved, event);
      expect(saved.doseTakenAt, medicationNow);
      expect(saved.title, '✓ Updated Isoprinosin 2 tbl');
      expect(undo.saved.raw, contains('X-MOZ-LASTACK:20261202T175959Z'));
      await writer.undoMedicationDose(undo);
      expect(server.live[href]!.$1, fresh);
    },
  );

  test(
    'Thunderbird acknowledgements allow recording, clear and undo of a clear',
    () async {
      final (server, writer, event) = await _doseWriter();
      final source = event.source!;
      final href = source.resource.href;
      final changed = _ack(source.resource.raw, '20261202T175900Z');
      server.live[href] = (changed, '"ack"');
      final mark = (await writer.setMedicationDoseTaken(source, true))!;
      final marked = _storedDose(mark.saved, event);
      final newer = '20261202T180001Z';
      server.live[href] = (
        mark.saved.raw.replaceAll('20261202T175900Z', newer),
        '"newer"',
      );
      final clear = (await writer.setMedicationDoseTaken(
        marked.source!,
        false,
      ))!;
      expect(clear.saved.raw, changed.replaceAll('20261202T175900Z', newer));
      final latest = '20261202T180002Z';
      server.live[href] = (
        clear.saved.raw.replaceAll(newer, latest),
        '"latest"',
      );
      await writer.undoMedicationDose(clear);
      final restored = (await writer.cache.snapshot()).resources.single;
      expect(_storedDose(restored, event).doseTakenAt, medicationNow);
      expect(
        restored
            .parse()
            .calendars
            .single
            .components('VEVENT')
            .first
            .property('X-MOZ-LASTACK')
            ?.rawValue,
        latest,
      );
    },
  );

  test(
    'a dose schedule conflict refreshes the cache and a second mark works',
    () async {
      final (server, writer, event) = await _doseWriter();
      final source = event.source!;
      final fresh = source.resource.raw.replaceFirst(
        'DURATION:PT30M',
        'DURATION:PT20M',
      );
      expect(fresh, isNot(source.resource.raw));
      server.live[source.resource.href] = (fresh, '"changed"');
      await expectLater(
        writer.setMedicationDoseTaken(source, true),
        throwsA(isA<ResourceConflict>()),
      );
      expect(server.mutations, isEmpty);
      final stored = (await writer.cache.snapshot()).resources.single;
      expect(stored.raw, fresh);
      final current = _storedDose(stored, event);
      expect(
        await writer.setMedicationDoseTaken(current.source!, true),
        isNotNull,
      );
    },
  );

  test(
    'undo protects third-party changes to the recorded occurrence',
    () async {
      final (server, writer, event) = await _doseWriter();
      final mark = (await writer.setMedicationDoseTaken(event.source!, true))!;
      final raw = mark.saved.raw.replaceFirst(
        'SUMMARY:✓ Isoprinosin',
        'SUMMARY:✓ Renamed',
      );
      server.live[mark.saved.href] = (raw, '"renamed"');
      await expectLater(
        writer.undoMedicationDose(mark),
        throwsA(isA<ResourceConflict>()),
      );
      expect((await writer.cache.snapshot()).resources.single.raw, raw);
    },
  );

  test(
    'whole-plan deletion removes resources including taken records',
    () async {
      final (server, writer, event) = await _doseWriter();
      final mark = (await writer.setMedicationDoseTaken(event.source!, true))!;
      final history = MedicationHistory.find(
        await writer.cache.snapshot(),
        medicationIdIn(mark.saved)!,
      )!;
      await writer.saveMedication(
        MedicationChange.end(history, medicationNow, deleteWhole: true),
      );
      expect(server.live, isNot(contains(mark.saved.href)));
      expect((await writer.cache.snapshot()).resources, isEmpty);
    },
  );

  test(
    'oversized calendar PUT is refused before reaching the server',
    () async {
      final server = _Server(_ics());
      await expectLater(
        server.client.putResource(
          _calendar.href,
          _href,
          List<int>.filled(maxCalendarBytes + 1, 0),
          const ResourcePrecondition.newResource(),
        ),
        throwsA(isA<CalendarInputLimit>()),
      );
      expect(server.mutations, isEmpty);
    },
  );
}
