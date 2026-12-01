import 'dart:async';
import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_file.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;
import 'package:xml/xml.dart';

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

void main() {
  setUpAll(zones.initializeTimeZones);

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
}
