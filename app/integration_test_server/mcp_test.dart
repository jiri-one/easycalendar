import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/mcp/journal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'package:timezone/data/latest_all.dart' as zones;

import '../test/support/invitations.dart' show sample;
import '../test/support/medication.dart';
import 'fixtures.dart';
import 'mcp_support.dart';

void main() {
  zones.initializeTimeZones();

  test('a cache migration error stays off the stdio protocol', () async {
    final profile = await McpProfile.create(testDav);
    final mcp = await McpProcess.start(profile);
    await mcp.initialize();
    await mcp.call('sync_now');
    final state = Directory(path.join(profile.appDirectory, 'mcp'));
    final cache = state.listSync().singleWhere(
      (file) => file.path.endsWith('-cache.sqlite'),
    );
    final db = sqlite3.open(cache.path);
    db.execute('DROP TABLE calendar');
    db.execute('PRAGMA user_version = 2');
    db.close();
    await mcp.call('sync_now', {}, 'internal');
    expect(await mcp.request('ping'), isEmpty);
  });

  test('settles a pending scheduling rewrite against DAViCal Go', () async {
    final proxy = await DavTestProxy.start();
    final profile = await McpProfile.create(proxy.uri);
    final mcp = await McpProcess.start(profile);
    await mcp.initialize();
    final created = await mcp.call('calendar_create', {
      'name': 'Scheduling settlement',
    });
    final calendar = Uri.parse(map(created['calendar'])['href'] as String);
    final remote = http.Client();
    addTearDown(remote.close);
    addTearDown(() async {
      final result = await remote.delete(
        testDav.resolve(calendar.path),
        headers: {'Authorization': basicAuthorization()},
      );
      expect(result.statusCode, 204);
    });
    final since = DateTime.now().microsecondsSinceEpoch;
    final ics =
        """
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:easycalendar-scheduling-settle-$since
DTSTAMP:20261001T120000Z
DTSTART:20261219T180000Z
ORGANIZER:mailto:attendee@example.invalid
ATTENDEE;PARTSTAT=ACCEPTED:mailto:organizer@example.invalid
SUMMARY:Meeting for journal settlement
END:VEVENT
END:VCALENDAR
""";
    final journalPath = Directory(path.join(profile.appDirectory, 'mcp'))
        .listSync()
        .singleWhere((entry) => entry.path.endsWith('-journal.sqlite'))
        .path;
    final journal = ChangeJournal(journalPath);
    final interrupted = journal.batch('calendar_import');
    final member = calendar.resolve('scheduling-rewrite.ics');
    interrupted.begin(
      ChangeKind.event,
      calendar,
      member,
      after: encodeIcalendar(ics),
    );
    journal.close();
    final uncertain = {'changeId': interrupted.id};
    final href = member.toString();
    final put = await remote.put(
      testDav.resolve(member.path),
      body: encodeIcalendar(ics),
      headers: {
        'Authorization': basicAuthorization(),
        'If-None-Match': '*',
        'Content-Type': 'text/calendar; charset=utf-8',
      },
    );
    expect(put.statusCode, 201);
    final stored = await mcp.call('event_get', {'href': href, 'raw': true});
    final scheduled = Platform.environment['ENABLE_SCHEDULING'] == 'true';
    expect(
      (stored['icalendar'] as String).contains('SCHEDULE-STATUS='),
      scheduled,
    );

    proxy.reject = (request) => request.method == 'GET' ? 503 : null;
    Future<Map<String, Object?>> journalStep() async {
      final item = maps((await mcp.call('changes_list'))['changes'])
          .singleWhere((item) => item['changeId'] == uncertain['changeId']);
      return maps(item['steps']).single;
    }

    expect((await journalStep())['state'], 'uncertain');
    proxy.reject = null;
    expect((await journalStep())['state'], 'applied');
    final unchanged = await remote.get(
      testDav.resolve(member.path),
      headers: {
        'Authorization': basicAuthorization(),
        'Accept-Encoding': 'identity',
      },
    );
    final oldEtag = unchanged.headers['etag']!;
    final next = (stored['icalendar'] as String).replaceFirst(
      '20261219T180000Z',
      '20261219T190000Z',
    );
    final changeJournal = ChangeJournal(journalPath);
    final move = changeJournal.batch('event_update');
    move.begin(
      ChangeKind.event,
      calendar,
      member,
      before: unchanged.bodyBytes,
      beforeEtag: oldEtag,
      after: encodeIcalendar(next),
    );
    changeJournal.close();
    final moved = await remote.put(
      testDav.resolve(member.path),
      body: encodeIcalendar(next),
      headers: {
        'Authorization': basicAuthorization(),
        'If-Match': oldEtag,
        'Content-Type': 'text/calendar; charset=utf-8',
      },
    );
    expect(moved.statusCode, 204);
    final rescheduled = await mcp.call('event_get', {
      'href': href,
      'raw': true,
    });
    expect(
      rescheduled['icalendar'],
      contains(scheduled ? 'PARTSTAT=NEEDS-ACTION' : 'PARTSTAT=ACCEPTED'),
    );
    final settledMove = maps((await mcp.call('changes_list'))['changes'])
        .singleWhere((entry) => entry['changeId'] == move.id);
    expect(maps(settledMove['steps']).single['state'], 'applied');
    await undo(mcp, {'changeId': move.id});
    final restored = await get(mcp, href);
    expect(restored['start'], '2026-12-19T18:00:00.000Z');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('stdio tools and conditional undo against DAViCal Go', () async {
    final proxy = await DavTestProxy.start();
    final profile = await McpProfile.create(proxy.uri);
    final mcp = await McpProcess.start(profile);
    await mcp.initialize();
    final catalog = await mcp.request('tools/list');
    expect(maps(catalog['tools']).map((tool) => tool['name']).toSet(), {
      'calendar_list',
      'calendar_create',
      'calendar_update',
      'calendar_set_visibility',
      'event_list',
      'event_search',
      'event_get',
      'event_create',
      'event_update',
      'event_delete',
      'medication_dose_taken',
      'medication_plan_get',
      'medication_plan_save',
      'medication_plan_end',
      'invitation_respond',
      'calendar_import',
      'calendar_export',
      'sync_now',
      'changes_list',
      'change_undo',
    });
    final invalid = await mcp.request('tools/call', {
      'name': 'event_create',
      'arguments': {'unknown': true},
    });
    expect(invalid['isError'], true);
    expect(await profile.hasOwner('one.jiri.easycalendar'), isFalse);
    expect(
      await mcp
          .call('calendar_list')
          .then((r) => maps(r['calendars']).map((c) => c['name'])),
      containsAll(['Personal', 'Work']),
    );
    expect((await mcp.call('sync_now'))['desktopSync'], 'closed');

    final createdCalendar = await mcp.call('calendar_create', {
      'name': 'MCP Protocol Test',
    });
    final calendar = map(createdCalendar['calendar'])['href']! as String;
    final realCalendar = testDav.resolve(Uri.parse(calendar).path);
    final alternate = http.Client();
    addTearDown(alternate.close);
    addTearDown(() async {
      final result = await alternate.delete(
        realCalendar,
        headers: {'Authorization': basicAuthorization()},
      );
      expect(result.statusCode, 204);
    });
    await mcp.call('change_undo', {
      'changeId': createdCalendar['changeId'],
    }, 'unsupported_precondition');
    final rename = await mcp.call('calendar_update', {
      'calendar': calendar,
      'name': 'MCP Renamed',
      'color': '#123456',
    });
    expect(map(rename['calendar'])['color'], '#123456');
    expect(map(rename['calendar'])['name'], 'MCP Renamed');
    final clear = await mcp.call('calendar_update', {
      'calendar': calendar,
      'color': null,
    });
    expect(map(clear['calendar'])['color'], isNull);
    await undo(mcp, clear);
    await undo(mcp, rename);
    expect(
      await mcp
          .call('calendar_list')
          .then(
            (r) =>
                maps(r['calendars']).singleWhere((c) => c['href'] == calendar),
          ),
      containsPair('name', 'MCP Protocol Test'),
    );

    final create = await mcp.call('event_create', {
      'calendar': calendar,
      'title': 'MCP průběh',
      'notes': 'Original notes',
      'start': '2026-12-03T08:30',
      'end': '2026-12-03T09:00',
    });
    expect(create['desktopSync'], 'closed');
    final href = changedHref(create);
    var event = await get(mcp, href);
    expect(event['start'], '2026-12-03T07:30:00.000Z');
    expect(event['reminders'], [
      {'secondsBefore': 900},
    ]);
    final raw = await mcp.call('event_get', {'href': href, 'raw': true});
    expect(
      raw['icalendar'],
      contains('DTSTART;TZID=Europe/Prague:20261203T083000'),
    );
    expect(raw['icalendar'], contains('BEGIN:VTIMEZONE'));
    expect(raw['icalendar'], contains('TZID:Europe/Prague'));
    const search = {
      'query': 'prubeh',
      'from': '2026-12-01',
      'until': '2026-12-04',
    };
    expect(
      await mcp
          .call('event_search', search)
          .then((r) => maps(r['events']).single['href']),
      href,
    );

    final hide = await mcp.call('calendar_set_visibility', {
      'calendar': calendar,
      'visible': false,
    });
    expect(map(hide['calendar'])['visible'], false);
    expect(
      await occurrences(mcp, until: '2026-12-04', includeHidden: false),
      isNot(contains(containsPair('href', href))),
    );
    final hidden = maps((await mcp.call('event_search', search))['events'])
        .single;
    expect(hidden, containsPair('calendarVisible', false));
    expect(
      (await mcp.call('event_search', {
        ...search,
        'includeHidden': false,
      }))['events'],
      isEmpty,
    );
    expect(
      await occurrences(mcp, calendar: calendar, until: '2026-12-04'),
      hasLength(1),
    );
    await undo(mcp, hide);
    expect(
      map(
        (await mcp.call('calendar_set_visibility', {
          'calendar': calendar,
          'visible': true,
        }))['calendar'],
      )['visible'],
      true,
    );

    final update = await updateEvent(mcp, event, 'all', {
      'title': 'MCP Updated',
    });
    expect((await get(mcp, href))['title'], 'MCP Updated');
    await updateEvent(mcp, event, 'all', {'title': 'Stale'}, error: 'conflict');
    await undo(mcp, update);
    event = await get(mcp, href);
    expect(event['title'], 'MCP průběh');
    final deletion = await mcp.call('event_delete', {
      ...key(event),
      'scope': 'all',
    });
    await mcp.call('event_get', {'href': href}, 'not_found');
    await undo(mcp, deletion);
    expect((await get(mcp, href))['notes'], 'Original notes');
    final discard = await mcp.call('event_create', {
      'calendar': calendar,
      'title': 'MCP undo create',
      'start': '2026-12-04',
    });
    final inverse = await undo(mcp, discard);
    await mcp.call('event_get', {'href': changedHref(discard)}, 'not_found');
    await undo(mcp, inverse);
    expect((await get(mcp, changedHref(discard)))['title'], 'MCP undo create');
    await mcp.call('change_undo', {
      'changeId': discard['changeId'],
    }, 'already_undone');

    final realHref = testDav.resolve(Uri.parse(href).path);
    final remote = connect(alternate, url: testDav);
    var saw412 = false;
    final racing = await get(mcp, href);
    proxy.beforeForward = (request) async {
      if (request.method != 'PUT' || request.uri.path != realHref.path) return;
      proxy.beforeForward = null;
      final stored = (await remote.getResourceForWrite(
        realCalendar,
        realHref,
      ))!;
      final bytes = encodeIcalendar(
        stored.raw.replaceAll('Original notes', 'Concurrent update'),
      );
      await remote.putResource(
        realCalendar,
        realHref,
        bytes,
        ResourcePrecondition.existing(stored),
      );
    };
    proxy.afterForward = (request, response) {
      if (request.method == 'PUT' && response.statusCode == 412) saw412 = true;
    };
    await updateEvent(mcp, racing, 'all', {'title': 'Race'}, error: 'conflict');
    expect(saw412, true);
    expect((await get(mcp, href))['notes'], 'Concurrent update');
    proxy.afterForward = null;
    await mcp.call('change_undo', {'changeId': create['changeId']}, 'conflict');

    final repeat = await mcp.call('event_create', {
      'calendar': calendar,
      'title': 'MCP Series',
      'start': '2026-12-07T10:00',
      'repeat': {'preset': 'daily', 'count': 5},
    });
    final series = changedHref(repeat);
    Future<List<Map<String, Object?>>> slots() async =>
        (await occurrences(
              mcp,
              calendar: calendar,
              from: '2026-12-07',
              until: '2026-12-13',
            ))
            .where(
              (event) => (event['title'] as String).startsWith('MCP Series'),
            )
            .toList();
    var items = await slots();
    expect(items, hasLength(5));
    final page = await mcp.call('event_search', {
      'query': 'MCP Series',
      'from': '2026-12-07',
      'until': '2026-12-13',
      'calendar': calendar,
      'limit': 2,
      'offset': 2,
    });
    expect(page['nextOffset'], 4);
    expect(
      maps(page['events']).map((item) => item['recurrenceId']),
      items.skip(2).take(2).map((item) => item['recurrenceId']),
    );
    expect(
      RegExp(r'^[A-Za-z0-9_-]{11}$')
          .hasMatch(items.first['recurrenceId'] as String),
      true,
    );
    final only = await updateEvent(mcp, items[1], 'only', {
      'title': 'MCP Series Only',
      'start': '2026-12-09T14:30',
    });
    final moved = await mcp.call('event_get', key(items[1], etag: false));
    expect(map(moved['event'])['start'], '2026-12-09T13:30:00.000Z');
    expect(map(moved['event'])['recurrenceId'], items[1]['recurrenceId']);
    await undo(mcp, only);
    items = await slots();
    final following = await updateEvent(mcp, items[2], 'following', {
      'title': 'MCP Series Following',
    });
    expect(maps(following['changes']), hasLength(2));
    expect((await slots()).map((e) => e['title']), [
      'MCP Series',
      'MCP Series',
      'MCP Series Following',
      'MCP Series Following',
      'MCP Series Following',
    ]);
    await undo(mcp, following);
    final all = await updateEvent(mcp, (await slots()).last, 'all', {
      'title': 'MCP Series All',
    });
    expect((await slots()).map((e) => e['title']).toSet(), {'MCP Series All'});
    await undo(mcp, all);
    for (final (scope, remaining) in [
      ('only', 4),
      ('following', 2),
      ('all', 0),
    ]) {
      items = await slots();
      final deleted = await mcp.call('event_delete', {
        ...key(items[2]),
        'scope': scope,
      });
      expect(await slots(), hasLength(remaining));
      await undo(mcp, deleted);
      expect(await slots(), hasLength(5));
    }
    expect((await get(mcp, series))['recurrenceId'], isNotNull);
    final exception = await updateEvent(mcp, (await slots())[2], 'only', {
      'title': 'MCP Series Detached',
    });
    final master = (await slots()).first;
    final changeRule = {
      ...key(master),
      'scope': 'all',
      'changes': {
        'repeat': {'preset': 'none'},
      },
    };
    final needsDrop = await mcp.call(
      'event_update',
      changeRule,
      'detached_occurrences',
    );
    expect(maps(needsDrop['detached']), hasLength(1));
    final dropped = await mcp.call('event_update', {
      ...changeRule,
      'drop_detached': true,
    });
    expect(await slots(), hasLength(1));
    await undo(mcp, dropped);
    await undo(mcp, exception);

    final birthday = await mcp.call('event_create', {
      'calendar': calendar,
      'title': 'MCP Birthday',
      'start': '2026-12-10',
      'type': 'birthday',
      'age': 31,
      'reminders': [
        {'at': '09:00'},
        {'daysBefore': 2, 'at': '17:00'},
      ],
    });
    final bday = await get(mcp, changedHref(birthday));
    expect(bday['birthYear'], 1995);
    expect(bday['age'], 31);
    expect(bday['end'], '2026-12-11');
    expect(bday['reminders'], [
      {'secondsBefore': -32400},
      {'secondsBefore': 111600},
    ]);
    expect(
      (await occurrences(
        mcp,
        calendar: calendar,
        from: '2027-12-10',
        until: '2027-12-11',
      )).single['age'],
      32,
    );
    await updateEvent(mcp, bday, 'all', {'birthYear': 1996});
    final birthdayRaw = await mcp.call('event_get', {
      'href': changedHref(birthday),
      'raw': true,
    });
    expect(
      birthdayRaw['icalendar'],
      contains('X-EASYCALENDAR-BIRTH-YEAR:1996'),
    );

    final input = await profile.createIcs('import.ics', '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:easycalendar-mcp-import-1
DTSTAMP:20261001T120000Z
DTSTART;VALUE=DATE:20261218
SUMMARY:Imported one
X-EXAMPLE-IMPORT:preserved
END:VEVENT
BEGIN:VEVENT
UID:easycalendar-mcp-import-2
DTSTAMP:20261001T120000Z
DTSTART;VALUE=DATE:20261219
SUMMARY:Imported two
END:VEVENT
END:VCALENDAR
''');
    final import = await mcp.call('calendar_import', {
      'calendar': calendar,
      'ics': await File(input).readAsString(),
      'on_conflict': 'skip',
      'drop_participants': true,
    });
    expect(import['imported'], 2);
    expect(maps(import['changes']), hasLength(2));
    expect(
      (await mcp.call('calendar_import', {
        'calendar': calendar,
        'path': input,
      }))['skipped'],
      2,
    );
    final export = await mcp.call('calendar_export', {'calendar': calendar});
    expect(export['ics'], contains('X-EXAMPLE-IMPORT:preserved'));
    final exportPath = path.join(profile.directory.path, 'export.ics');
    expect(
      (await mcp.call('calendar_export', {
        'calendar': calendar,
        'path': exportPath,
      }))['path'],
      exportPath,
    );
    expect(await File(exportPath).readAsString(), export['ics']);
    expect((await FileStat.stat(exportPath)).mode & 0x3f, 0);
    await mcp.call('calendar_export', {
      'calendar': calendar,
      'path': exportPath,
    }, 'filesystem');
    await undo(mcp, import);
    expect(
      (await mcp.call('calendar_export', {'calendar': calendar}))['ics'],
      isNot(contains('Imported one')),
    );

    final medication = medicationChange(
      isoprinosin(
        packs: const [
          MedicationPack(4, 1, [420]),
          MedicationPack(4.5, 1, [420]),
        ],
      ),
      calendar: realCalendar,
    );
    final planHrefs = <String>[];
    for (final draft in medication.drafts) {
      final uid = medicationSeriesUid(draft);
      final member = realCalendar.resolve('$uid.ics');
      await remote.putResource(
        realCalendar,
        member,
        encodeIcalendar(
          newCalendarEvent(
            draft,
            uid,
            medicationNow,
            medication.state.plan.zone,
          ).serialize(),
        ),
        const ResourcePrecondition.newResource(),
      );
      planHrefs.add(Uri.parse(calendar).resolve('$uid.ics').toString());
    }
    final dose = await get(mcp, planHrefs.first);
    expect(dose, containsPair('planId', medication.state.id));
    expect(dose, containsPair('planRole', 'dose'));
    final call = await get(mcp, planHrefs.last);
    expect(call, containsPair('planRole', 'call'));
    final planEvents = await occurrences(mcp, until: '2026-12-15');
    expect(
      planEvents.where((event) => event['planId'] == medication.state.id),
      isNotEmpty,
    );
    final matches = maps(
      (await mcp.call('event_search', {
        'query': 'Isoprinosin',
        'from': '2026-12-01',
        'until': '2026-12-15',
      }))['events'],
    );
    expect(matches.map((event) => event['planRole']).toSet(), {'dose', 'call'});
    Future<List<Object?>> readPlan() async => [
      for (final href in planHrefs)
        (await mcp.call('event_get', {'href': href, 'raw': true}))['icalendar'],
    ];
    final rawPlan = await readPlan();
    final doseArgs = {
      'href': dose['href'],
      'etag': dose['etag'],
      'recurrenceId': dose['recurrenceId'],
    };
    for (final scope in ['all', 'following']) {
      final rejected = await mcp.call('event_delete', {
        ...doseArgs,
        'scope': scope,
      }, 'medication_plan');
      expect(rejected['planId'], medication.state.id);
      expect(rejected['message'], contains('medication_plan_end'));
      await mcp.call('event_update', {
        ...doseArgs,
        'scope': scope,
        'changes': {'start': '2026-12-03T08:00'},
      }, 'medication_plan');
    }
    await mcp.call('event_update', {
      ...doseArgs,
      'scope': 'only',
      'changes': {'type': 'event'},
    }, 'medication_plan');
    final movedDose = await mcp.call('event_update', {
      ...doseArgs,
      'scope': 'only',
      'changes': {'start': '2026-12-03T08:00'},
    });
    await undo(mcp, movedDose);
    final freshDose = await get(mcp, planHrefs.first);
    final removed = await mcp.call('event_delete', {
      ...doseArgs,
      'etag': freshDose['etag'],
      'scope': 'only',
    });
    await undo(mcp, removed);
    final removedCall = await mcp.call('event_delete', {
      'href': call['href'],
      'etag': call['etag'],
      'scope': 'all',
    });
    await undo(mcp, removedCall);
    await mcp.call('event_update', {
      ...key(await get(mcp, planHrefs.last)),
      'scope': 'all',
      'changes': {'start': '2026-12-03T08:30'},
    }, 'medication_plan');
    await mcp.call('event_update', {
      ...key(await get(mcp, planHrefs.first)),
      'scope': 'only',
      'changes': {'start': '2026-12-03T08:30', 'end': '2026-12-03T09:30'},
    }, 'medication_plan');

    final single = await get(mcp, planHrefs[planHrefs.length - 2]);
    expect(single['recurring'], false);
    await mcp.call('event_delete', {
      ...key(single),
      'scope': 'only',
    }, 'medication_plan');
    final movedSingle = await mcp.call('event_update', {
      ...key(single),
      'scope': 'all',
      'changes': {'start': '2026-12-11T08:00'},
    });
    final shifted = await get(mcp, single['href'] as String);
    expect(shifted['localStart'], '2026-12-11T08:00:00');
    expect(shifted['localEnd'], '2026-12-11T08:30:00');
    await undo(mcp, movedSingle);
    final deletedSingle = await mcp.call('event_delete', {
      ...key(await get(mcp, single['href'] as String)),
      'scope': 'all',
    });
    await undo(mcp, deletedSingle);
    expect(await readPlan(), rawPlan);

    var puts = 0;
    proxy.reject = (request) {
      if (request.method == 'PUT' && ++puts == 2) return 409;
      return null;
    };
    final rolledBack = await mcp.call('calendar_import', {
      'calendar': calendar,
      'path': input,
    }, 'partial_import');
    proxy.reject = null;
    expect(rolledBack['rolledBack'], true);
    expect(maps(rolledBack['changes']).map((step) => step['state']).toSet(), {
      'rolled_back',
    });
    expect(
      (await mcp.call('calendar_export', {'calendar': calendar}))['ics'],
      isNot(contains('Imported one')),
    );
    await mcp.call('change_undo', {
      'changeId': rolledBack['changeId'],
    }, 'already_undone');

    puts = 0;
    proxy.responseStatus = (request, response) {
      if (request.method == 'PUT' &&
          ++puts == 2 &&
          response.statusCode == 201) {
        return 503;
      }
      return null;
    };
    final uncertain = await mcp.call('calendar_import', {
      'calendar': calendar,
      'path': input,
    }, 'partial_write');
    proxy.responseStatus = null;
    final uncertainSteps = maps(uncertain['changes']);
    expect(uncertainSteps.map((step) => step['state']), [
      'applied',
      'uncertain',
    ]);
    expect(uncertainSteps.map((step) => step['present']), [true, true]);
    final settled = maps((await mcp.call('changes_list'))['changes'])
        .singleWhere((change) => change['changeId'] == uncertain['changeId']);
    expect(maps(settled['steps']).map((step) => step['state']), [
      'applied',
      'applied',
    ]);
    await undo(mcp, uncertain);
    expect(
      (await mcp.call('calendar_export', {'calendar': calendar}))['ics'],
      isNot(contains('Imported one')),
    );

    final schedule = Platform.environment['ENABLE_SCHEDULING'] == 'true';
    final outlook = sample('outlook');
    final uid = outlook.uid;
    await removeEvent(remote, realCalendar, uid);
    if (schedule) {
      final organizer = connect(
        alternate,
        url: testDav,
        user: 'easycalendar-organizer',
        password: 'easycalendar-organizer-local',
      );
      final inbox = testDav.resolve('/easycalendar-organizer/.in/');
      final item = inbox.resolve('easycalendar$uid.ics');
      addTearDown(() async {
        final reply = await organizer.getResource(inbox, item);
        if (reply != null) await organizer.deleteResource(reply);
      });
    }
    final fixture = File(path.absolute('test/fixtures/invitations/outlook.ics'))
        .path;
    final request = {
      'path': fixture,
      'calendar': calendar,
      'response': 'accept',
      'save_to': path.join(profile.directory.path, 'reply.ics'),
    };
    var accept = await mcp.call('invitation_respond', request);
    expect(accept['delivery'], schedule ? 'server' : 'draft');
    expect(accept['schedulingMayNotify'], true);
    if (schedule) {
      final reversal = await undo(mcp, accept);
      final notice = map(reversal['invitationReply']);
      expect(notice['message'], contains('organizer already has'));
      expect(map(notice['replyAgain'])['tool'], 'invitation_respond');
      expect(reversal['calendarRestored'], true);
      expect(reversal['schedulingMayNotify'], true);
      await mcp.call('event_get', {'href': changedHref(accept)}, 'not_found');
      accept = await mcp.call('invitation_respond', request);
    } else {
      expect(accept['reply'], contains('PARTSTAT=ACCEPTED'));
      expect(
        await File(accept['savedTo'] as String).readAsString(),
        accept['reply'],
      );
    }
    final inviteHref = changedHref(accept);
    var stored = await get(mcp, inviteHref);
    final tentative = await mcp.call('invitation_respond', {
      ...key(stored, recurrenceId: false),
      'response': 'tentative',
    });
    expect(tentative['delivery'], anyOf('server', 'draft'));
    if (tentative['delivery'] == 'draft') {
      expect(tentative['reply'], contains('PARTSTAT=TENTATIVE'));
    }
    stored = await get(mcp, inviteHref);
    final decline = await mcp.call('invitation_respond', {
      ...key(stored, recurrenceId: false),
      'response': 'decline',
    });
    expect(decline['delivery'], 'draft');
    expect(decline['reply'], contains('PARTSTAT=DECLINED'));
    await undo(mcp, decline);

    final cancellation = await File(
      'test/fixtures/invitations/outlook-cancelled.ics',
    ).readAsString();
    final cancelled = await mcp.call('invitation_respond', {
      'ics': cancellation,
      'response': 'keep_cancelled',
    });
    expect(cancelled['delivery'], 'none');
    expect(cancelled['schedulingMayNotify'], true);
    expect((await get(mcp, inviteHref))['cancelled'], true);
    await undo(mcp, cancelled);

    final data = Directory(path.join(profile.appDirectory, 'mcp'));
    expect((await data.stat()).mode & 0x1ff, 0x1c0);
    final journal = await data.list().singleWhere(
      (file) => file.path.endsWith('-journal.sqlite'),
    );
    expect((await journal.stat()).mode & 0x1ff, 0x180);

    final restarted = await McpProcess.start(profile);
    await restarted.initialize();
    final changes = await restarted.call('changes_list', {'limit': 200});
    expect(
      maps(changes['changes']),
      contains(containsPair('changeId', create['changeId'])),
    );
    await mcp.call('change_undo', {
      'changeId': createdCalendar['changeId'],
    }, 'calendar_not_empty');
    expect(await profile.hasOwner('one.jiri.easycalendar'), false);
  }, timeout: const Timeout(Duration(minutes: 3)));
}

Future<Map<String, Object?>> get(McpProcess mcp, String href) async =>
    map((await mcp.call('event_get', {'href': href}))['event']);

Map<String, Object?> key(
  Map<String, Object?> event, {
  bool etag = true,
  bool recurrenceId = true,
}) => {
  'href': event['href'],
  if (etag) 'etag': event['etag'],
  if (recurrenceId && event['recurrenceId'] != null)
    'recurrenceId': event['recurrenceId'],
};

Future<Map<String, Object?>> updateEvent(
  McpProcess mcp,
  Map<String, Object?> event,
  String scope,
  Map<String, Object?> fields, {
  String? error,
}) => mcp.call('event_update', {
  ...key(event),
  'scope': scope,
  'changes': fields,
}, error);

Future<List<Map<String, Object?>>> occurrences(
  McpProcess mcp, {
  String? calendar,
  String from = '2026-12-01',
  required String until,
  bool? includeHidden,
}) async => maps(
  (await mcp.call('event_list', {
    'calendar': ?calendar,
    'from': from,
    'until': until,
    'includeHidden': ?includeHidden,
  }))['events'],
);
