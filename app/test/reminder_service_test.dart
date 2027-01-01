import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/reminder_history.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:easycalendar/data/account_service.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/reminder_calendar.dart';
import 'package:easycalendar/data/reminder_store.dart';
import 'package:easycalendar/reminder_service.dart';
import 'package:easycalendar/ui/reminder_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;
import 'package:xml/xml.dart';

import 'support/ical_fixtures.dart';
import 'support/medication.dart';

class _Passwords implements PasswordStore {
  _Passwords(this.secret);

  final String secret;

  @override
  Future<String?> read(String key) async => secret;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

class _DavServer {
  _DavServer(this.calendar, Map<Uri, CalendarResource> initial) {
    for (final entry in initial.entries) {
      live[entry.key] = (entry.value.raw, entry.value.etag);
    }
  }

  final CalendarInfo calendar;
  final live = <Uri, (String raw, String etag)>{};
  final puts = <Uri>[];
  var _version = 10;
  var _syncToken = 1;
  Future<http.Response?> Function(http.Request request)? intercept;

  void setRemote(Uri href, String raw, String etag) {
    live[href] = (raw, etag);
    _syncToken++;
  }

  late final http.Client httpClient = MockClient((request) async {
    if (intercept != null) {
      final reply = await intercept!(request);
      if (reply != null) return reply;
    }
    final url = request.url;
    switch (request.method) {
      case 'PROPFIND':
        if (url == calendar.href) {
          return _calendarPropfind();
        }
        final stored = live[url];
        if (stored == null) return http.Response('', 404);
        return _multistatus([(url, stored.$2, null)]);
      case 'REPORT':
        if (request.body.contains('sync-collection')) {
          return _multistatus([
            for (final entry in live.entries) (entry.key, entry.value.$2, null),
          ], syncToken: 'token-$_syncToken');
        }
        if (request.body.contains('calendar-multiget')) {
          final doc = XmlDocument.parse(request.body);
          final hrefs = doc
              .findAllElements('href', namespace: '*')
              .map((node) => calendar.href.resolve(node.innerText.trim()))
              .toList();
          return _multistatus([
            for (final href in hrefs)
              if (live[href] case final stored?) (href, stored.$2, stored.$1),
          ]);
        }
        return _multistatus([
          for (final entry in live.entries) (entry.key, entry.value.$2, null),
        ]);
      case 'GET':
        final stored = live[url];
        return stored == null
            ? http.Response('', 404)
            : http.Response.bytes(
                utf8.encode(stored.$1),
                200,
                headers: {'etag': stored.$2},
              );
      case 'PUT':
        puts.add(url);
        final stored = live[url];
        if (stored != null
            ? request.headers['if-match'] != stored.$2
            : request.headers['if-none-match'] != '*') {
          return http.Response('', 412);
        }
        final tag = '"${++_version}"';
        _syncToken++;
        live[url] = (utf8.decode(request.bodyBytes), tag);
        return http.Response(
          '',
          stored == null ? 201 : 204,
          headers: {'etag': tag},
        );
      case 'DELETE':
        final stored = live[url];
        if (stored == null || request.headers['if-match'] != stored.$2) {
          return http.Response('', 412);
        }
        _syncToken++;
        live.remove(url);
        return http.Response('', 204);
    }
    throw StateError('Unexpected ${request.method} $url');
  });

  http.Response _calendarPropfind() {
    final xml = XmlBuilder();
    xml.element(
      'D:multistatus',
      namespaces: {'DAV:': 'D', caldav: 'C'},
      nest: () {
        xml.element(
          'D:response',
          nest: () {
            xml.element('D:href', nest: calendar.href.path);
            xml.element(
              'D:propstat',
              nest: () {
                xml.element(
                  'D:prop',
                  nest: () {
                    xml.element(
                      'D:resourcetype',
                      nest: () {
                        xml.element('D:collection');
                        xml.element('C:calendar');
                      },
                    );
                    xml.element('D:displayname', nest: calendar.name);
                    xml.element(
                      'C:supported-calendar-component-set',
                      nest: () =>
                          xml.element('C:comp', attributes: {'name': 'VEVENT'}),
                    );
                    xml.element(
                      'D:current-user-privilege-set',
                      nest: () {
                        xml.element(
                          'D:privilege',
                          nest: () => xml.element('D:read'),
                        );
                        xml.element(
                          'D:privilege',
                          nest: () => xml.element('D:write-content'),
                        );
                      },
                    );
                  },
                );
                xml.element('D:status', nest: 'HTTP/1.1 200 OK');
              },
            );
          },
        );
      },
    );
    return http.Response.bytes(
      utf8.encode(xml.buildDocument().toXmlString()),
      207,
    );
  }

  http.Response _multistatus(
    List<(Uri, String, String?)> entries, {
    String? syncToken,
  }) {
    final xml = XmlBuilder();
    xml.element(
      'D:multistatus',
      namespaces: {'DAV:': 'D', caldav: 'C'},
      nest: () {
        for (final (href, etag, raw) in entries) {
          xml.element(
            'D:response',
            nest: () {
              xml.element('D:href', nest: href.path);
              xml.element(
                'D:propstat',
                nest: () {
                  xml.element(
                    'D:prop',
                    nest: () {
                      xml.element('D:getetag', nest: etag);
                      if (raw != null) {
                        xml.element('C:calendar-data', nest: raw);
                      }
                    },
                  );
                  xml.element('D:status', nest: 'HTTP/1.1 200 OK');
                },
              );
            },
          );
        }
        if (syncToken != null) {
          xml.element('D:sync-token', nest: syncToken);
        }
      },
    );
    return http.Response.bytes(
      utf8.encode(xml.buildDocument().toXmlString()),
      207,
    );
  }
}

class _Harness {
  _Harness._(
    this.directory,
    this.server,
    this.service,
    this._invokeHandler,
    this.profile,
  );

  final Directory directory;
  final _DavServer server;
  final ReminderService service;
  final Future<dynamic> Function(MethodCall call) Function() _invokeHandler;
  ReminderProfile profile;
  var sounds = 0;
  var windowNotifies = 0;
  var expands = 0;
  final quitCalls = <Object?>[];

  Future<void> callChannel(String method, [Object? arguments]) =>
      _invokeHandler()(MethodCall(method, arguments));

  Future<void> waitFor(
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 5),
    String? reason,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!predicate()) {
      if (DateTime.now().isAfter(deadline)) {
        fail(reason ?? 'Timed out waiting for condition');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> waitIdle() =>
      waitFor(() => !service.hasActiveWork, reason: 'Service remained busy');

  Map<String, ReminderMark> marks() {
    final store = ReminderStore('${directory.path}/reminders/state.sqlite');
    try {
      return store.marks(reminderAccountId(profile.account!));
    } finally {
      store.close();
    }
  }

  Future<void> dispose() async {
    if (quitCalls.isEmpty) {
      await callChannel('quit');
      await waitFor(
        () => quitCalls.isNotEmpty,
        reason: 'Service did not complete quit',
      );
    }
    service.state.dispose();
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  }

  static Future<_Harness> start({
    required tz.Location zone,
    required DateTime Function() now,
    required List<CalendarResource> resources,
    Duration undoDuration = const Duration(seconds: 6),
    Future<List<Reminder>> Function(
      ReminderSnapshot snapshot,
      tz.Location zone,
      DateTime from,
      DateTime until,
    )?
    expand,
    Future<tz.Location?> Function({tz.Location? previous})? readZone,
  }) async {
    final directory = await Directory.systemTemp.createTemp('reminder-svc-');
    final calendar = CalendarInfo(
      href: medicationCalendar.href,
      name: medicationCalendar.name,
      readOnly: false,
    );
    final account = Account(
      secretKey: 'fixture-key',
      url: calendar.href,
      username: 'fixture',
    );
    final profile = (
      account: account,
      preferences: const CalendarPreferences({'language': 'en'}),
      calendars: [calendar],
    );
    final server = _DavServer(calendar, {
      for (final resource in resources) resource.href: resource,
    });
    final reminderCalendar = ReminderCalendar(
      directory.path,
      _Passwords('fixture-password'),
      server.httpClient,
      now: now,
    );
    late _Harness harness;
    Future<dynamic> Function(MethodCall call)? channelHandler;
    final service = ReminderService(
      directory.path,
      zone,
      readProfile: (_) async => harness.profile,
      calendar: reminderCalendar,
      expand: (snapshot, location, from, until) async {
        harness.expands++;
        if (expand != null) {
          return expand(snapshot, location, from, until);
        }
        return scheduleReminders(
          snapshot.calendar,
          location,
          from: from,
          until: until,
          addresses: snapshot.addresses,
        );
      },
      playSound: () async => harness.sounds++,
      notifyWindow: () async => harness.windowNotifies++,
      readZone: readZone ?? ({previous}) async => zone,
      now: now,
      undoDuration: undoDuration,
      invokeChannel: <T>(method, [arguments]) async {
        if (method == 'ready') return 1048 as T;
        if (method == 'quit') harness.quitCalls.add(arguments);
        return null;
      },
      setChannelHandler: (handler) => channelHandler = handler,
      scheduleWarmUpFrame: () {},
      startTimers: false,
    );
    harness = _Harness._(
      directory,
      server,
      service,
      () => channelHandler!,
      profile,
    );
    await service.start();
    await harness.waitIdle();
    return harness;
  }
}

CalendarResource _ordinaryEvent(
  String uid,
  String title,
  String dtstart, {
  List<String> properties = const [],
  List<String> siblingTriggers = const [],
}) => CalendarResource(
  calendar: medicationCalendar.href,
  href: medicationCalendar.href.resolve('$uid.ics'),
  etag: '"event-$uid"',
  raw: vcalendar(
    vevent(uid, [
      'SUMMARY:$title',
      'DTSTART;TZID=Europe/Prague:$dtstart',
      'DURATION:PT1H',
      ...properties,
      for (final trigger in ['PT0S', ...siblingTriggers]) ...[
        'BEGIN:VALARM',
        'ACTION:DISPLAY',
        'TRIGGER:$trigger',
        'END:VALARM',
      ],
    ]),
  ),
);

void main() {
  late tz.Location prague;

  setUpAll(() {
    zones.initializeTimeZones();
    prague = tz.getLocation('Europe/Prague');
  });

  List<CalendarResource> doseResources() =>
      medicationResources(medicationChange(isoprinosin(callLead: null)));

  group('ending a series from the reminder card', () {
    final now = DateTime.utc(2026, 12, 3, 7, 5);
    final series = _ordinaryEvent(
      'recurring',
      'Pick up medicine',
      '20261203T080000',
      properties: ['RRULE:FREQ=DAILY;COUNT=4'],
      siblingTriggers: ['-PT5M', 'PT15M'],
    );

    test('dismisses the occurrence and its future alarm, notifies, reloads and undoes', () async {
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [series],
      );
      addTearDown(harness.dispose);
      final service = harness.service;
      final due = service.state.value.due;
      expect(due, hasLength(2));
      final siblings = scheduleReminders(
        CalendarSnapshot([medicationCalendar], [series]),
        prague,
        from: now.subtract(const Duration(hours: 1)),
        until: now.add(const Duration(hours: 1)),
      );
      final future = siblings.singleWhere((r) => r.trigger.isAfter(now));
      final expansions = harness.expands;
      service.doneForGood(due.first);
      expect(service.state.value.due, isEmpty);
      expect(service.state.value.saving, isTrue);
      await harness.waitIdle();

      expect(harness.server.puts, [series.href]);
      expect(harness.server.live[series.href]!.$1, contains('COUNT=1'));
      expect(harness.windowNotifies, 1);
      expect(harness.expands, expansions + 1);
      expect(service.state.value.canUndo, isTrue);
      final dismissed = harness.marks();
      expect(siblings, hasLength(3));
      for (final reminder in siblings) {
        expect(
          dismissed[reminder.key]?.disposition,
          ReminderDisposition.dismissed,
        );
      }

      service.undo();
      await harness.waitIdle();
      expect(harness.server.puts, [series.href, series.href]);
      expect(harness.server.live[series.href]!.$1, series.raw);
      expect(harness.windowNotifies, 2);
      expect(service.state.value.due.map((r) => r.key), due.map((r) => r.key));
      expect(service.state.value.canUndo, isFalse);
      expect(harness.marks().containsKey(future.key), isFalse);
    });

    test(
      'silences the last occurrence without a write, with a local undo',
      () async {
        final last = _ordinaryEvent(
          'last',
          'Last',
          '20261203T080000',
          properties: ['RRULE:FREQ=DAILY;COUNT=1'],
          siblingTriggers: ['-PT5M', 'PT15M'],
        );
        final harness = await _Harness.start(
          zone: prague,
          now: () => now,
          resources: [last],
        );
        addTearDown(harness.dispose);
        final service = harness.service;
        final due = service.state.value.due;
        expect(due, hasLength(2));
        final later = scheduleReminders(
          CalendarSnapshot([medicationCalendar], [last]),
          prague,
          from: now,
          until: now.add(const Duration(hours: 1)),
        ).single;
        service.doneForGood(due.first);
        await harness.waitIdle();
        expect(harness.server.puts, isEmpty);
        expect(harness.windowNotifies, 0);
        expect(service.state.value.due, isEmpty);
        expect(
          harness.marks()[later.key]?.disposition,
          ReminderDisposition.dismissed,
        );
        expect(service.state.value.canUndo, isTrue);
        service.undo();
        expect(
          service.state.value.due.map((r) => r.key),
          due.map((r) => r.key),
        );
        expect(harness.marks().containsKey(later.key), isFalse);
      },
    );

    test(
      'silences an alarm of the occurrence beyond the schedule horizon',
      () async {
        final early = _ordinaryEvent(
          'early',
          'Pay the rent',
          '20261203T080000',
          properties: ['RRULE:FREQ=DAILY;COUNT=5'],
          siblingTriggers: ['-P3D'],
        );
        final harness = await _Harness.start(
          zone: prague,
          now: () => now,
          resources: [early],
        );
        addTearDown(harness.dispose);
        final service = harness.service;
        final ahead = service.state.value.due.singleWhere(
          (r) => r.event.start.day == 6,
        );
        final onTheDay = scheduleReminders(
          CalendarSnapshot([medicationCalendar], [early]),
          prague,
          from: DateTime.utc(2026, 12, 6),
          until: DateTime.utc(2026, 12, 7),
        ).singleWhere((r) => r.occurrence == ahead.occurrence);
        service.doneForGood(ahead);
        await harness.waitIdle();
        expect(harness.server.puts, [early.href]);
        expect(
          harness.marks()[onTheDay.key]?.disposition,
          ReminderDisposition.dismissed,
        );
        service.undo();
        await harness.waitIdle();
        expect(harness.server.live[early.href]!.$1, early.raw);
        expect(harness.marks().containsKey(onTheDay.key), isFalse);
      },
    );

    for (final (name, resource, arrange, cause)
        in <(String, CalendarResource, void Function(_DavServer), Matcher)>[
          (
            'conflict',
            series,
            (server) => server.setRemote(
              series.href,
              series.raw.replaceFirst('COUNT=4', 'COUNT=5'),
              '"outside"',
            ),
            isA<ResourceConflict>(),
          ),
          (
            'unsupported',
            _ordinaryEvent(
              'multi',
              'Multiple rules',
              '20261203T080000',
              properties: ['RRULE:FREQ=DAILY;COUNT=4', 'RRULE:FREQ=WEEKLY'],
            ),
            (_) {},
            isA<UnsupportedEventEdit>(),
          ),
          (
            'offline',
            series,
            (server) => server.intercept = (request) async {
              if (request.method == 'GET') {
                throw http.ClientException('offline');
              }
              return null;
            },
            equals(CalendarError.network),
          ),
          (
            'uncertain',
            series,
            (server) =>
                server.intercept = (request) async =>
                    request.method == 'PUT' ? http.Response('', 503) : null,
            equals(CalendarError.writeNeedsSync),
          ),
        ]) {
      test('$name restores the reminder and reports the failure', () async {
        final harness = await _Harness.start(
          zone: prague,
          now: () => now,
          resources: [resource],
        );
        addTearDown(harness.dispose);
        final service = harness.service;
        final before = service.state.value.due.map((r) => r.key).toList();
        arrange(harness.server);

        service.doneForGood(service.state.value.due.first);
        await harness.waitIdle();
        expect(harness.server.puts, isEmpty);
        expect(service.state.value.canUndo, isFalse);
        expect(service.state.value.due.map((r) => r.key), before);
        expect(
          service.state.value.error,
          isA<ReminderSeriesWriteError>().having(
            (e) => e.cause,
            'cause',
            cause,
          ),
        );
        expect(harness.windowNotifies, name == 'uncertain' ? 1 : 0);
      });
    }

    test('an event deleted elsewhere closes its reminder quietly', () async {
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [series],
      );
      addTearDown(harness.dispose);
      final service = harness.service;
      harness.server.live.remove(series.href);

      service.doneForGood(service.state.value.due.first);
      await harness.waitIdle();
      expect(harness.server.puts, isEmpty);
      expect(service.state.value.canUndo, isFalse);
      expect(service.state.value.due, isEmpty);
      expect(service.state.value.error, isNull);
    });

    test('undo brings back a later occurrence that the cut hid', () async {
      var clock = DateTime.utc(2026, 12, 2, 7, 5);
      final daily = _ordinaryEvent(
        'daily',
        'Water the plants',
        '20261202T080000',
        properties: ['RRULE:FREQ=DAILY;COUNT=4'],
      );
      final harness = await _Harness.start(
        zone: prague,
        now: () => clock,
        resources: [daily],
      );
      addTearDown(harness.dispose);
      final service = harness.service;
      final earlier = service.state.value.due.single;
      service.snooze(earlier, const Duration(hours: 25));
      clock = DateTime.utc(2026, 12, 3, 7, 5);
      await service.tick();
      await harness.waitIdle();
      final later = service.state.value.due.single;
      expect(later.event.start.day, 3);
      clock = DateTime.utc(2026, 12, 3, 8, 10);
      await service.tick();
      await harness.waitIdle();
      final before = {earlier.key, later.key};
      expect(service.state.value.due.map((r) => r.key).toSet(), before);

      service.doneForGood(
        service.state.value.due.singleWhere((r) => r.key == earlier.key),
      );
      await harness.waitIdle();
      expect(harness.server.live[daily.href]!.$1, contains('COUNT=1'));
      expect(service.state.value.due, isEmpty);

      service.undo();
      await harness.waitIdle();
      expect(harness.server.live[daily.href]!.$1, daily.raw);
      expect(service.state.value.due.map((r) => r.key).toSet(), before);
    });

    test(
      'undo while queued restores the selection without a second write',
      () async {
        final resource = _ordinaryEvent(
          'daily',
          'Daily',
          '20261203T080000',
          properties: ['RRULE:FREQ=DAILY;COUNT=4'],
          siblingTriggers: ['-P1D'],
        );
        final harness = await _Harness.start(
          zone: prague,
          now: () => now,
          resources: [resource],
        );
        addTearDown(harness.dispose);
        final service = harness.service;
        final due = service.state.value.due;
        final current = due.singleWhere((r) => r.event.start.day == 3);
        final tomorrow = due.singleWhere((r) => r.event.start.day == 4);
        final started = Completer<void>();
        final release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        harness.server.intercept = (request) async {
          if (request.method == 'PUT' && !started.isCompleted) {
            started.complete();
            await release.future;
          }
          return null;
        };

        service.doneForGood(current);
        await started.future.timeout(const Duration(seconds: 2));
        service.doneForGood(tomorrow);
        expect(service.state.value.due, isEmpty);
        service.undo();
        expect(service.state.value.due.single.key, tomorrow.key);
        release.complete();
        await harness.waitIdle();
        expect(harness.server.puts, [resource.href]);
        expect(service.state.value.due, isEmpty);
      },
    );

    for (final changeAccount in [false, true]) {
      test(
        changeAccount
            ? 'undo does not cross an account change during save'
            : 'undo during save restores the series and reminder marks',
        () async {
          final harness = await _Harness.start(
            zone: prague,
            now: () => now,
            resources: [series],
          );
          addTearDown(harness.dispose);
          final service = harness.service;
          final due = service.state.value.due;
          final started = Completer<void>();
          final release = Completer<void>();
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
          final writeAccounts = <String>[];
          harness.server.intercept = (request) async {
            if (request.method == 'PUT') {
              writeAccounts.add(
                utf8.decode(
                  base64Decode(request.headers['authorization']!.substring(6)),
                ),
              );
              if (!started.isCompleted) {
                started.complete();
                await release.future;
              }
            }
            return null;
          };

          service.doneForGood(due.first);
          await started.future.timeout(const Duration(seconds: 2));
          service.undo();
          expect(service.state.value.undoing, isTrue);
          if (changeAccount) {
            harness.profile = (
              account: Account(
                secretKey: 'fixture-second',
                url: harness.profile.account!.url,
                username: 'second',
              ),
              calendars: harness.profile.calendars,
              preferences: harness.profile.preferences,
            );
            service.sync();
          }
          release.complete();
          await harness.waitIdle();
          expect(service.state.value.error, isNull);
          expect(service.state.value.canUndo, isFalse);
          if (changeAccount) {
            expect(writeAccounts, ['fixture:fixture-password']);
            expect(harness.server.live[series.href]!.$1, contains('COUNT=1'));
            expect(
              harness.marks().values.any(
                (mark) => mark.disposition == ReminderDisposition.dismissed,
              ),
              isFalse,
            );
          } else {
            expect(writeAccounts, [
              'fixture:fixture-password',
              'fixture:fixture-password',
            ]);
            expect(harness.server.live[series.href]!.$1, series.raw);
            expect(
              service.state.value.due.map((r) => r.key),
              due.map((r) => r.key),
            );
          }
        },
      );
    }

    test('undo reports an outside edit without overwriting it', () async {
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [series],
      );
      addTearDown(harness.dispose);
      final service = harness.service;
      service.doneForGood(service.state.value.due.first);
      await harness.waitIdle();
      final changed = harness.server.live[series.href]!.$1.replaceFirst(
        'Pick up medicine',
        'Outside edit',
      );
      harness.server.setRemote(series.href, changed, '"outside"');
      service.undo();
      await harness.waitIdle();
      expect(harness.server.live[series.href]!.$1, changed);
      expect(harness.server.puts, [series.href]);
      expect(
        service.state.value.error,
        isA<ReminderSeriesWriteError>().having(
          (e) => e.cause,
          'cause',
          isA<ResourceConflict>(),
        ),
      );
    });
  });

  test('taking one dose immediately frees remaining reminders while saving in background', () async {
    // 2026-12-03 08:30 Prague: Dec 2 19:00 and Dec 3 07:00 doses + an 08:00 meeting.
    final now = DateTime.utc(2026, 12, 3, 7, 30);
    final doses = doseResources().take(2).toList();
    final event = _ordinaryEvent('standup', 'Standup', '20261203T080000');
    final harness = await _Harness.start(
      zone: prague,
      now: () => now,
      resources: [...doses, event],
    );
    addTearDown(harness.dispose);

    expect(harness.service.state.value.due, hasLength(3));
    final dueDoses = harness.service.state.value.due
        .where((r) => r.isDose)
        .toList();
    final dueEvent = harness.service.state.value.due.singleWhere(
      (r) => !r.isDose,
    );
    final firstDose = dueDoses.first;
    final secondDose = dueDoses.last;
    final firstHref = firstDose.event.source!.resource.href;

    final putStarted = Completer<void>();
    final releasePut = Completer<void>();
    harness.server.intercept = (request) async {
      if (request.method == 'PUT' && request.url == firstHref) {
        if (!putStarted.isCompleted) putStarted.complete();
        await releasePut.future;
      }
      return null;
    };

    // Clicking Taken on dose 1 immediately hides it and leaves everything else actionable.
    harness.service.primary(firstDose);
    expect(
      harness.service.state.value.due.map((r) => r.key),
      unorderedEquals([secondDose.key, dueEvent.key]),
    );
    expect(harness.service.state.value.saving, isTrue);
    expect(harness.service.state.value.canUndo, isTrue);
    expect(harness.service.state.value.undoing, isFalse);

    await putStarted.future.timeout(const Duration(seconds: 2));

    // While dose 1 is still saving over CalDAV, Done and Snooze work immediately.
    harness.service.primary(dueEvent);
    expect(harness.service.state.value.due.map((r) => r.key), [secondDose.key]);
    harness.service.snooze(secondDose, const Duration(minutes: 5));
    expect(harness.service.state.value.due, isEmpty);
    expect(harness.service.state.value.saving, isTrue);
    expect(harness.service.state.value.canUndo, isTrue);

    // Dose 1 completing must not overwrite the last action's undo (dose 2's snooze).
    releasePut.complete();
    await harness.waitIdle();
    expect(harness.service.state.value.saving, isFalse);
    expect(harness.service.state.value.due, isEmpty);
    expect(harness.server.live[firstHref]!.$1, contains('SUMMARY:✓'));

    harness.service.undo();
    expect(harness.service.state.value.due.map((r) => r.key), [secondDose.key]);
  });

  test(
    'distinct dose resources save concurrently and coalesce schedule reloads',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7, 30);
      final doses = doseResources().take(2).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: doses,
      );
      addTearDown(harness.dispose);

      final due = harness.service.state.value.due;
      expect(due, hasLength(2));
      final href1 = due[0].event.source!.resource.href;
      final href2 = due[1].event.source!.resource.href;
      expect(href1, isNot(href2));

      final started1 = Completer<void>();
      final started2 = Completer<void>();
      final release1 = Completer<void>();
      final release2 = Completer<void>();
      harness.server.intercept = (request) async {
        if (request.method == 'PUT' && request.url == href1) {
          if (!started1.isCompleted) started1.complete();
          await release1.future;
        } else if (request.method == 'PUT' && request.url == href2) {
          if (!started2.isCompleted) started2.complete();
          await release2.future;
        }
        return null;
      };

      final expandsBefore = harness.expands;
      harness.service.primary(due[0]);
      harness.service.primary(due[1]);
      expect(harness.service.state.value.due, isEmpty);
      expect(harness.service.state.value.saving, isTrue);

      // Both PUT requests must be in flight simultaneously.
      await Future.wait([started1.future, started2.future])
          .timeout(const Duration(seconds: 2));

      release1.complete();
      release2.complete();
      await harness.waitIdle();

      expect(harness.server.live[href1]!.$1, contains('SUMMARY:✓'));
      expect(harness.server.live[href2]!.$1, contains('SUMMARY:✓'));
      expect(harness.service.state.value.saving, isFalse);
      expect(harness.service.state.value.due, isEmpty);
      expect(harness.expands - expandsBefore, 1);
    },
  );

  test(
    'multiple doses in the same recurring resource serialize without conflicts',
    () async {
      // 2026-12-03 19:00 Prague: Dec 2 19:00 and Dec 3 19:00 share one recurring .ics.
      final now = DateTime.utc(2026, 12, 3, 18);
      final singleSeries = doseResources().take(1).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: singleSeries,
      );
      addTearDown(harness.dispose);

      final due = harness.service.state.value.due;
      expect(due, hasLength(2));
      expect(
        due[0].event.source!.resource.href,
        due[1].event.source!.resource.href,
      );

      harness.service.primary(due[0]);
      harness.service.primary(due[1]);
      expect(harness.service.state.value.due, isEmpty);

      await harness.waitIdle();
      expect(harness.service.state.value.error, isNull);
      expect(harness.service.state.value.due, isEmpty);
      final stored = harness.server.live[singleSeries.single.href]!.$1;
      expect(RegExp(medicationTakenProperty).allMatches(stored).length, 2);
    },
  );

  test('undoing a queued dose cancels it immediately without a CalDAV write', () async {
    final now = DateTime.utc(2026, 12, 3, 18);
    final singleSeries = doseResources().take(1).toList();
    final harness = await _Harness.start(
      zone: prague,
      now: () => now,
      resources: singleSeries,
    );
    addTearDown(harness.dispose);

    final due = harness.service.state.value.due;
    expect(due, hasLength(2));
    final firstPutStarted = Completer<void>();
    final releaseFirstPut = Completer<void>();
    harness.server.intercept = (request) async {
      if (request.method == 'PUT' && !firstPutStarted.isCompleted) {
        firstPutStarted.complete();
        await releaseFirstPut.future;
      }
      return null;
    };

    harness.service.primary(due[0]);
    await firstPutStarted.future.timeout(const Duration(seconds: 2));
    // Second dose shares the same resource href, so it queues behind the first.
    harness.service.primary(due[1]);
    expect(harness.service.state.value.due, isEmpty);

    // Undoing while queued restores it immediately without ever writing it.
    harness.service.undo();
    expect(harness.service.state.value.due.map((r) => r.key), [due[1].key]);
    expect(harness.service.state.value.canUndo, isFalse);

    releaseFirstPut.complete();
    await harness.waitIdle();
    expect(harness.server.puts, hasLength(1));
    expect(harness.service.state.value.due.map((r) => r.key), [due[1].key]);
  });

  test(
    'undoing an in-flight dose automatically reverses it after the write lands',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7);
      final singleSeries = doseResources().take(1).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: singleSeries,
      );
      addTearDown(harness.dispose);

      final dose = harness.service.state.value.due.single;
      final putStarted = Completer<void>();
      final releasePut = Completer<void>();
      harness.server.intercept = (request) async {
        if (request.method == 'PUT' && !putStarted.isCompleted) {
          putStarted.complete();
          await releasePut.future;
        }
        return null;
      };

      harness.service.primary(dose);
      await putStarted.future.timeout(const Duration(seconds: 2));

      harness.service.undo();
      expect(harness.service.state.value.undoing, isTrue);
      expect(harness.service.state.value.saving, isTrue);

      releasePut.complete();
      await harness.waitIdle();

      expect(harness.server.puts, hasLength(2));
      expect(
        harness.server.live[singleSeries.single.href]!.$1,
        isNot(contains(medicationTakenProperty)),
      );
      expect(harness.service.state.value.due.map((r) => r.key), [dose.key]);
      expect(harness.service.state.value.saving, isFalse);
      expect(harness.service.state.value.undoing, isFalse);
      expect(harness.service.state.value.canUndo, isFalse);
      expect(harness.service.state.value.error, isNull);
    },
  );

  test(
    'a failed dose returns with its error while a sibling dose succeeds',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7, 30);
      final doses = doseResources().take(2).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: doses,
      );
      addTearDown(harness.dispose);

      final due = harness.service.state.value.due;
      expect(due, hasLength(2));
      final failHref = due[0].event.source!.resource.href;
      final okHref = due[1].event.source!.resource.href;

      final okStarted = Completer<void>();
      final releaseOk = Completer<void>();
      harness.server.intercept = (request) async {
        if (request.method == 'PUT' && request.url == failHref) {
          return http.Response('', 503);
        }
        if (request.method == 'PUT' && request.url == okHref) {
          if (!okStarted.isCompleted) okStarted.complete();
          await releaseOk.future;
        }
        return null;
      };

      harness.service.primary(due[0]);
      harness.service.primary(due[1]);
      await okStarted.future.timeout(const Duration(seconds: 2));
      await harness.waitFor(
        () => harness.service.state.value.error != null,
        reason: 'Failed dose did not report an error',
      );
      expect(harness.service.state.value.due.map((r) => r.key), [due[0].key]);

      // Completing dose 2 must not clear dose 1's error or restore dose 2.
      releaseOk.complete();
      await harness.waitIdle();
      expect(harness.service.state.value.due.map((r) => r.key), [due[0].key]);
      expect(harness.service.state.value.error, isNotNull);
      expect(harness.server.live[okHref]!.$1, contains('SUMMARY:✓'));
      expect(harness.server.live[failHref]!.$1, isNot(contains('SUMMARY:✓')));
    },
  );

  test(
    'a conflict where another client already recorded the dose leaves no error',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7, 30);
      final singleSeries = doseResources().take(1).toList();
      final event = _ordinaryEvent('standup', 'Standup', '20261203T080000');
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [...singleSeries, event],
      );
      addTearDown(harness.dispose);

      final dose = harness.service.state.value.due.singleWhere((r) => r.isDose);
      final other = harness.service.state.value.due.singleWhere(
        (r) => !r.isDose,
      );
      final href = dose.event.source!.resource.href;
      final remoteTaken = EventResource(
        singleSeries.single,
        dose.event.source!,
        prague,
      ).setMedicationDoseTaken(true, now);
      harness.server.setRemote(href, remoteTaken, '"remote-taken"');

      final errorsSeen = <Object?>[];
      harness.service.state.addListener(
        () => errorsSeen.add(harness.service.state.value.error),
      );

      harness.service.primary(dose);
      await harness.waitIdle();
      expect(harness.service.state.value.due.map((r) => r.key), [other.key]);
      expect(harness.service.state.value.error, isNull);
      expect(errorsSeen.where((error) => error != null), isEmpty);
    },
  );

  test('untaken dose conflict survives an overlapping tick rebuild without staying hidden', () async {
    final now = DateTime.utc(2026, 12, 3, 7);
    final singleSeries = doseResources().take(1).toList();
    var currentZone = prague;
    final conflictExpandStarted = Completer<void>();
    final releaseConflictExpand = Completer<void>();
    var blockNextExpand = false;
    final harness = await _Harness.start(
      zone: prague,
      now: () => now,
      resources: singleSeries,
      readZone: ({previous}) async => currentZone,
      expand: (snapshot, location, from, until) async {
        if (blockNextExpand) {
          blockNextExpand = false;
          conflictExpandStarted.complete();
          await releaseConflictExpand.future;
        }
        return scheduleReminders(
          snapshot.calendar,
          location,
          from: from,
          until: until,
          addresses: snapshot.addresses,
        );
      },
    );
    addTearDown(harness.dispose);

    final dose = harness.service.state.value.due.single;
    final href = dose.event.source!.resource.href;
    // Remote client changed DURATION while keeping the dose untaken and due.
    final modified = singleSeries.single.raw.replaceFirst(
      'DURATION:PT30M',
      'DURATION:PT45M',
    );
    harness.server.setRemote(href, modified, '"remote-duration"');
    blockNextExpand = true;

    harness.service.primary(dose);
    await conflictExpandStarted.future.timeout(const Duration(seconds: 2));
    // Trigger a zone-change tick rebuild that supersedes the conflict rebuild.
    currentZone = tz.UTC;
    await harness.service.tick();
    releaseConflictExpand.complete();
    await harness.waitIdle();

    expect(harness.service.state.value.due.map((r) => r.key), [dose.key]);
    expect(harness.service.state.value.error, isNotNull);
  });

  test('failed in-flight dose undo after Esc with remaining reminders resurfaces for retry', () async {
    final now = DateTime.utc(2026, 12, 3, 7, 30);
    final doses = doseResources().take(1).toList();
    final event = _ordinaryEvent('standup', 'Standup', '20261203T080000');
    final harness = await _Harness.start(
      zone: prague,
      now: () => now,
      resources: [...doses, event],
    );
    addTearDown(harness.dispose);

    final dose = harness.service.state.value.due.singleWhere((r) => r.isDose);
    final href = dose.event.source!.resource.href;
    harness.service.primary(dose);
    await harness.waitIdle();

    final undoStarted = Completer<void>();
    final releaseUndo = Completer<void>();
    var failUndo = true;
    harness.server.intercept = (request) async {
      if (request.method == 'PUT' && request.url == href && failUndo) {
        failUndo = false;
        undoStarted.complete();
        await releaseUndo.future;
        return http.Response('', 503);
      }
      return null;
    };

    final notifiesBefore = harness.windowNotifies;
    harness.service.undo();
    await undoStarted.future.timeout(const Duration(seconds: 2));
    // Esc snoozes the remaining event with a hidden undo strip while dose undo is in flight.
    harness.service.escape();
    expect(harness.service.state.value.visible, isFalse);

    releaseUndo.complete();
    await harness.waitIdle();
    // Failed undo must resurface with retryable undo and notify the desktop window.
    expect(harness.service.state.value.visible, isTrue);
    expect(harness.service.state.value.canUndo, isTrue);
    expect(harness.service.state.value.error, isNotNull);
    expect(harness.windowNotifies, greaterThan(notifiesBefore));

    harness.service.undo();
    await harness.waitIdle();
    expect(harness.service.state.value.due.map((r) => r.key), [dose.key]);
    expect(
      harness.server.live[href]!.$1,
      isNot(contains(medicationTakenProperty)),
    );
  });

  test(
    'uncertain save failure notifies the desktop calendar window to reconcile',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7);
      final singleSeries = doseResources().take(1).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: singleSeries,
      );
      addTearDown(harness.dispose);

      final dose = harness.service.state.value.due.single;
      harness.server.intercept = (request) async =>
          request.method == 'PUT' ? http.Response('', 503) : null;

      final notifiesBefore = harness.windowNotifies;
      harness.service.primary(dose);
      await harness.waitIdle();
      expect(harness.service.state.value.error, isNotNull);
      expect(harness.windowNotifies, greaterThan(notifiesBefore));
    },
  );

  test('slow undo failure preserves undo availability for retry', () async {
    final now = DateTime.utc(2026, 12, 3, 7);
    final singleSeries = doseResources().take(1).toList();
    final harness = await _Harness.start(
      zone: prague,
      now: () => now,
      resources: singleSeries,
      undoDuration: const Duration(milliseconds: 120),
    );
    addTearDown(harness.dispose);

    final dose = harness.service.state.value.due.single;
    harness.service.primary(dose);
    await harness.waitIdle();
    expect(harness.service.state.value.canUndo, isTrue);

    final undoStarted = Completer<void>();
    final releaseUndo = Completer<void>();
    var failOnce = true;
    harness.server.intercept = (request) async {
      if (request.method == 'PUT' && failOnce) {
        failOnce = false;
        undoStarted.complete();
        await releaseUndo.future;
        return http.Response('', 503);
      }
      return null;
    };

    harness.service.undo();
    await undoStarted.future.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(harness.service.state.value.visible, isTrue);
    expect(harness.service.state.value.undoing, isTrue);

    releaseUndo.complete();
    await harness.waitIdle();
    expect(harness.service.state.value.canUndo, isTrue);
    expect(harness.service.state.value.undoing, isFalse);
    expect(harness.service.state.value.error, isNotNull);

    // Retry succeeds and brings the dose back.
    harness.service.undo();
    await harness.waitIdle();
    expect(harness.service.state.value.due.map((r) => r.key), [dose.key]);
    expect(harness.service.state.value.error, isNull);
    expect(
      harness.server.live[singleSeries.single.href]!.$1,
      isNot(contains(medicationTakenProperty)),
    );
  });

  test(
    'escape hides immediately while saves finish and resurfaces on failure',
    () async {
      final now = DateTime.utc(2026, 12, 3, 11, 30);
      final doses = doseResources();
      final event = _ordinaryEvent('standup', 'Standup', '20261203T120000');
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [doses.first, event],
      );
      addTearDown(harness.dispose);

      final dose = harness.service.state.value.due.singleWhere((r) => r.isDose);
      final href = dose.event.source!.resource.href;
      final putStarted = Completer<void>();
      final releasePut = Completer<void>();
      harness.server.intercept = (request) async {
        if (request.method == 'PUT' && request.url == href) {
          if (!putStarted.isCompleted) putStarted.complete();
          await releasePut.future;
        }
        return null;
      };

      harness.service.primary(dose);
      await putStarted.future.timeout(const Duration(seconds: 2));
      harness.service.escape();
      expect(harness.service.state.value.visible, isFalse);

      releasePut.complete();
      await harness.waitIdle();
      expect(harness.service.state.value.visible, isFalse);
      expect(harness.server.live[href]!.$1, contains('SUMMARY:✓'));

      // Now test escaping a failing dose: it must resurface with the error.
      final harness2 = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [doses.first],
      );
      addTearDown(harness2.dispose);
      final dose2 = harness2.service.state.value.due.single;
      final put2Started = Completer<void>();
      final releasePut2 = Completer<void>();
      harness2.server.intercept = (request) async {
        if (request.method == 'PUT') {
          if (!put2Started.isCompleted) put2Started.complete();
          await releasePut2.future;
          return http.Response('', 503);
        }
        return null;
      };

      harness2.service.primary(dose2);
      await put2Started.future.timeout(const Duration(seconds: 2));
      harness2.service.escape();
      expect(harness2.service.state.value.visible, isFalse);

      releasePut2.complete();
      await harness2.waitIdle();
      expect(harness2.service.state.value.visible, isTrue);
      expect(harness2.service.state.value.due.map((r) => r.key), [dose2.key]);
      expect(harness2.service.state.value.error, isNotNull);
    },
  );

  test(
    'tick during an in-flight dose save does not resurrect it or replay sound',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7);
      final singleSeries = doseResources().take(1).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: singleSeries,
      );
      addTearDown(harness.dispose);

      expect(harness.sounds, 1);
      final dose = harness.service.state.value.due.single;
      final putStarted = Completer<void>();
      final releasePut = Completer<void>();
      harness.server.intercept = (request) async {
        if (request.method == 'PUT' && !putStarted.isCompleted) {
          putStarted.complete();
          await releasePut.future;
        }
        return null;
      };

      harness.service.primary(dose);
      await putStarted.future.timeout(const Duration(seconds: 2));
      await harness.service.tick();
      expect(harness.service.state.value.due, isEmpty);
      expect(harness.sounds, 1);

      releasePut.complete();
      await harness.waitIdle();
      expect(harness.service.state.value.due, isEmpty);
      expect(harness.sounds, 1);
    },
  );

  test(
    'quit waits for in-flight dose writes before closing and exiting',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7);
      final singleSeries = doseResources().take(1).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: singleSeries,
      );
      addTearDown(harness.dispose);

      final dose = harness.service.state.value.due.single;
      final putStarted = Completer<void>();
      final releasePut = Completer<void>();
      harness.server.intercept = (request) async {
        if (request.method == 'PUT' && !putStarted.isCompleted) {
          putStarted.complete();
          await releasePut.future;
        }
        return null;
      };

      harness.service.primary(dose);
      await putStarted.future.timeout(const Duration(seconds: 2));
      await harness.callChannel('quit');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(harness.quitCalls, isEmpty);

      releasePut.complete();
      await harness.waitFor(
        () => harness.quitCalls.isNotEmpty,
        reason: 'Service did not quit after in-flight dose finished',
      );
      expect(harness.quitCalls, [false]);
      expect(
        harness.server.live[singleSeries.single.href]!.$1,
        contains('SUMMARY:✓'),
      );
    },
  );

  test(
    'an in-progress sync does not block taking a dose or resurrect it',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7, 30);
      final doses = doseResources().take(2).toList();
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: doses,
      );
      addTearDown(harness.dispose);

      final due = harness.service.state.value.due;
      expect(due, hasLength(2));
      final syncStarted = Completer<void>();
      final releaseSync = Completer<void>();
      harness.server.intercept = (request) async {
        if (request.method == 'REPORT' && !syncStarted.isCompleted) {
          syncStarted.complete();
          await releaseSync.future;
        }
        return null;
      };

      harness.service.sync();
      await syncStarted.future.timeout(const Duration(seconds: 2));

      // Taking dose 0 works immediately in UI while sync is still running.
      harness.service.primary(due[0]);
      expect(harness.service.state.value.due.map((r) => r.key), [due[1].key]);
      expect(harness.service.state.value.saving, isTrue);

      // Releasing sync must not resurrect dose 0, and dose 0 saves right after.
      releaseSync.complete();
      await harness.waitIdle();
      expect(harness.service.state.value.due.map((r) => r.key), [due[1].key]);
      expect(harness.service.state.value.saving, isFalse);
      expect(
        harness.server.live[due[0].event.source!.resource.href]!.$1,
        contains('SUMMARY:✓'),
      );
    },
  );

  test(
    'a dose recorded on another device leaves the card at the next tick',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7);
      final series = doseResources().first;
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [series],
      );
      addTearDown(harness.dispose);

      final dose = harness.service.state.value.due.single;
      harness.server.setRemote(
        series.href,
        EventResource(
          series,
          dose.event.source!,
          prague,
        ).setMedicationDoseTaken(true, now),
        '"remote-taken"',
      );
      await harness.service.tick();
      await harness.waitIdle();

      expect(harness.service.state.value.visible, isFalse);
    },
  );

  test(
    'ticks ask the server only while a dose is due and the last sync worked',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7, 30);
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: [
          doseResources().first,
          _ordinaryEvent('standup', 'Standup', '20261203T080000'),
        ],
      );
      addTearDown(harness.dispose);
      final service = harness.service;
      var requests = 0;
      var reachable = false;
      harness.server.intercept = (request) async {
        requests++;
        return reachable ? null : http.Response('', 503);
      };
      Future<int> tick() async {
        requests = 0;
        await service.tick();
        await harness.waitIdle();
        return requests;
      }

      expect(await tick(), isPositive);
      expect(await tick(), 0);

      reachable = true;
      service.sync();
      await harness.waitIdle();
      expect(await tick(), isPositive);

      service.snooze(
        service.state.value.due.singleWhere((reminder) => reminder.isDose),
        const Duration(minutes: 5),
      );
      expect(service.state.value.due, hasLength(1));
      expect(await tick(), 0);
    },
  );

  test(
    'a tick queues no second try behind a refresh that waits for a dose record',
    () async {
      final now = DateTime.utc(2026, 12, 3, 7, 30);
      final harness = await _Harness.start(
        zone: prague,
        now: () => now,
        resources: doseResources().take(2).toList(),
      );
      addTearDown(harness.dispose);
      final service = harness.service;
      final putStarted = Completer<void>();
      final releasePut = Completer<void>();
      var tries = 0;
      harness.server.intercept = (request) async {
        if (request.method == 'PUT') {
          putStarted.complete();
          await releasePut.future;
        }
        if (request.url != harness.server.calendar.href) return null;
        tries++;
        return http.Response('', 503);
      };

      service.primary(service.state.value.due.first);
      await putStarted.future.timeout(const Duration(seconds: 2));
      service.sync();
      await service.tick();
      releasePut.complete();
      await harness.waitIdle();

      expect(tries, 1);
    },
  );
}
