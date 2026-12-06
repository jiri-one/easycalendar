import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/data/sync.dart';
import 'package:easycalendar/mcp/medication_input.dart';
import 'package:easycalendar/platform/linux_time_zone.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqlite3/sqlite3.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../test/support/medication.dart';
import 'fixtures.dart';
import 'mcp_support.dart';

const planSave = 'medication_plan_save';
const planGet = 'medication_plan_get';
const planEnd = 'medication_plan_end';

void main() {
  setUpAll(zones.initializeTimeZones);

  test(
    'evening alarms follow converted plans through CalDAV and undo',
    () async {
      final proxy = await DavTestProxy.start();
      final (profile, mcp, calendar) = await _session(proxy);
      final zone = tz.getLocation('Europe/Prague');
      final cases = [
        (
          MedicationPlan(
            name: 'Imunor',
            unit: 'vial',
            unitPreset: MedicationUnit.vial,
            start: DateTime.utc(2026, 12, 3, 6, 30),
            zone: zone,
            packs: const [
              MedicationPack(4, 1, [390], weekdays: [1, 4]),
              MedicationPack(4, 1, [390], weekdays: [1]),
            ],
            callLead: 13,
          ),
          '2026-12-03T06:30',
          '06:30',
          '-PT9H',
          8,
        ),
        (
          isoprinosin(
            packs: const [
              MedicationPack(50, 2, [420, 720, 1140]),
              MedicationPack(50, 1, [
                420,
                720,
                1140,
              ], continuesPreviousPack: true),
            ],
            callLead: 4,
          ),
          '2026-12-05T07:00',
          '07:00',
          '-PT9H30M',
          23,
        ),
      ];
      for (final (plan, cutoff, firstTime, trigger, count) in cases) {
        final created = await mcp.call(planSave, {
          'plan': _planInput(plan, calendar),
          'effectiveAt': '2026-12-02T18:00:00Z',
        });
        final id = created['planId'];
        final lookup = {'planId': id, 'at': cutoff};
        final original = await mcp.call(planGet, lookup);
        final originalRaw = await _raw(
          mcp,
          (original['hrefs'] as List).cast<String>(),
        );
        final request = map(original['saveInput']);
        final input = {
          ...request,
          'effectiveAt': cutoff,
          'plan': {
            ...map(request['plan']),
            'eveningReminder': {'time': '21:30'},
          },
        };
        final dry = await mcp.call(planSave, {...input, 'dryRun': true});
        expect(
          map(dry['summary'])['text'],
          contains('Reminder the evening before at'),
        );
        expect((await mcp.call(planGet, lookup))['revision'], 1);
        final saved = await mcp.call(planSave, input);
        expect(saved['summary'], dry['summary']);

        final cold = await McpProcess.start(profile);
        await cold.initialize();
        final loaded = await cold.call(planGet, lookup);
        expect(loaded['revision'], 2);
        expect(map(map(loaded['saveInput'])['plan'])['eveningReminder'], {
          'enabled': true,
          'time': '21:30',
        });
        final raw = await _raw(cold, (loaded['hrefs'] as List).cast<String>());
        final window = {
          'calendar': calendar.toString(),
          'from': '2026-12-02',
          'until': '2027-01-12',
        };
        final events = maps((await cold.call('event_list', window))['events']);
        var marked = 0;
        for (final event in events) {
          final start = wallIn(
            DateTime.parse(event['start'] as String),
            zone,
          ).toIso8601String();
          final expected =
              event['planRole'] == 'dose' &&
              start.compareTo(cutoff) >= 0 &&
              start.substring(11, 16) == firstTime;
          final master = IcalDocument.parse(raw[event['href']]!)
              .calendars
              .single
              .components('VEVENT')
              .single;
          final alarms = master.components('VALARM');
          expect(alarms.map((alarm) => alarm.property('TRIGGER')!.rawValue), [
            'PT0S',
            if (expected) trigger,
          ], reason: '${plan.name} ${event['planRole']} $start');
          expect(alarms.where(isEveningAlarm).length, expected ? 1 : 0);
          if (expected) marked++;
        }
        expect(marked, count);

        final ended = await cold.call(planEnd, {
          'planId': id,
          'expectedRevision': 2,
          'effectiveAt': '2026-12-13T00:00',
        });
        expect((await cold.call(planGet, lookup))['ended'], true);
        await undo(cold, ended);
        final deleted = await cold.call(planEnd, {
          'planId': id,
          'expectedRevision': 2,
          'deleteWhole': true,
        });
        await cold.call(planGet, lookup, 'not_found');
        await undo(cold, deleted);
        await undo(mcp, saved);
        final restored = await mcp.call(planGet, lookup);
        expect(map(restored['saveInput']), map(original['saveInput']));
        expect(
          await _raw(mcp, (restored['hrefs'] as List).cast<String>()),
          originalRaw,
        );
        await undo(mcp, created);
      }
      final today = dayOf(wallIn(DateTime.now(), zone));
      final single = MedicationPlan(
        name: 'Single morning dose',
        unit: 'vial',
        start: today.add(const Duration(hours: 6, minutes: 30)),
        zone: zone,
        packs: const [
          MedicationPack(1, 1, [390]),
        ],
        eveningReminderTime: defaultEveningReminderTime,
        callLead: null,
      );
      final created = await mcp.call(planSave, {
        'plan': _planInput(single, calendar),
        'effectiveAt': today.toIso8601String().substring(0, 19),
      });
      final href = (created['hrefs'] as List).single as String;
      Future<List<IcalComponent>> alarms() async =>
          IcalDocument.parse((await _raw(mcp, [href]))[href]!).calendars.single
              .components('VEVENT')
              .single
              .components('VALARM')
              .toList();
      Future<Map<String, Object?>> record(bool taken) async => mcp.call(
        'medication_dose_taken',
        {...key(await get(mcp, href)), 'taken': taken},
      );
      final marked = await record(true);
      expect(map(marked['event'])['takenAt'], isNotNull);
      expect(await alarms(), isEmpty);
      final cleared = await record(false);
      final restored = await alarms();
      expect(restored.map((alarm) => alarm.property('TRIGGER')!.rawValue), [
        'PT0S',
        '-PT9H',
      ]);
      expect(restored.where(isEveningAlarm), hasLength(1));
      await undo(mcp, cleared);
      expect(await alarms(), isEmpty);
      await undo(mcp, marked);
      expect((await alarms()).where(isEveningAlarm), hasLength(1));
      await undo(mcp, created);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'taken dose tool verifies CalDAV, retries once and journals undo',
    () async {
      final proxy = await DavTestProxy.start();
      final (profile, mcp, calendar) = await _session(proxy);
      final cache = await CalendarCache.open(profile.database);
      await cache.setPreferences({'language': 'cs', 'dateFormats': 'language'});
      await cache.close();
      final zone = tz.getLocation('Europe/Prague');
      final today = dayOf(wallIn(DateTime.now(), zone));
      final yesterday = shiftDays(today, -1);
      final tomorrow = shiftDays(today, 1);
      final plan = MedicationPlan(
        name: 'Isoprinosin',
        unit: 'tbl',
        start: yesterday.add(const Duration(hours: 19)),
        zone: zone,
        packs: const [
          MedicationPack(20, 1, [1140]),
        ],
        callLead: 1,
      );
      await mcp.call(planSave, {
        'plan': _planInput(plan, calendar),
        'effectiveAt': plan.start.toIso8601String().substring(0, 19),
      });
      final window = {
        'calendar': calendar.toString(),
        'from': yesterday.toIso8601String().substring(0, 10),
        'until': shiftDays(today, 25).toIso8601String().substring(0, 10),
      };
      final events = maps((await mcp.call('event_list', window))['events']);
      final doses = events
          .where((event) => event['planRole'] == 'dose')
          .toList();
      const tool = 'medication_dose_taken';
      Map<String, Object?> key(Map<String, Object?> event) => {
        'href': event['href'],
        'etag': event['etag'],
        'recurrenceId': ?event['recurrenceId'],
      };
      final first = doses.first;
      expect(
        (await mcp.call(tool, {
          'href': first['href'],
          'etag': first['etag'],
          'taken': true,
        }, 'invalid_input'))['message'],
        contains('recurrenceId'),
      );
      expect(
        (await mcp.call(tool, {
          ...key(doses[2]),
          'taken': true,
        }, 'invalid_input'))['message'],
        contains('dnešní'),
      );
      expect(
        doses[2]['start'],
        startsWith(tomorrow.toIso8601String().substring(0, 10)),
      );
      final call = events.singleWhere((event) => event['planRole'] == 'call');
      expect(
        (await mcp.call(tool, {
          ...key(call),
          'taken': true,
        }, 'invalid_input'))['message'],
        contains('plánované dávky'),
      );
      final client = http.Client();
      addTearDown(client.close);
      final dav = connect(client, url: testDav);
      final href = testDav.resolve(Uri.parse(first['href']! as String).path);
      final parent = testDav.resolve(calendar.path);
      var attempts = 0;
      proxy.beforeForward = (request) async {
        if (request.method != 'PUT' || ++attempts != 1) return;
        final prior = (await dav.getResourceForWrite(parent, href))!;
        await dav.putResource(
          parent,
          href,
          encodeIcalendar(
            prior.raw.replaceFirst(
              'BEGIN:VEVENT',
              'BEGIN:VEVENT\r\nX-MOZ-LASTACK:20261202T180000Z',
            ),
          ),
          ResourcePrecondition.existing(prior),
        );
      };
      final marked = await mcp.call(tool, {...key(first), 'taken': true});
      proxy.beforeForward = null;
      expect(attempts, 2);
      final saved = map(marked['event']);
      expect(saved['title'], '✓ Isoprinosin 1 tbl');
      expect(saved['takenAt'], endsWith('Z'));
      Future<Map<String, Object?>> readDose() async => map(
        (await mcp.call('event_get', {
          'href': first['href'],
          'recurrenceId': first['recurrenceId'],
        }))['event'],
      );
      final retrieved = await readDose();
      expect(retrieved['takenAt'], saved['takenAt']);
      final searched = maps(
        (await mcp.call('event_search', {
          ...window,
          'query': 'Isoprinosin',
        }))['events'],
      );
      expect(searched.first['takenAt'], saved['takenAt']);
      expect(searched[1], isNot(contains('takenAt')));
      final readback = (await dav.getResourceForWrite(parent, href))!;
      final root = readback.parse().calendars.single;
      expect(
        root.components('VEVENT').first.property('X-MOZ-LASTACK')?.text,
        '20261202T180000Z',
      );
      final override = root
          .components('VEVENT')
          .singleWhere((event) => event.property('RECURRENCE-ID') != null);
      expect(override.property('SUMMARY')?.text, saved['title']);
      expect(
        override.property(medicationTakenProperty)?.rawValue,
        matches(r'^\d{8}T\d{6}Z$'),
      );
      expect(override.components('VALARM'), isEmpty);

      final cleared = await mcp.call(tool, {...key(saved), 'taken': false});
      expect(map(cleared['event']), isNot(contains('takenAt')));
      final unmarked = (await dav.getResourceForWrite(parent, href))!;
      expect(
        unmarked.parse().calendars.single.components('VEVENT'),
        hasLength(1),
      );
      expect(map(cleared['event'])['reminders'], [
        {'secondsBefore': 0},
      ]);
      await undo(mcp, cleared);
      final restored = await readDose();
      expect(restored['takenAt'], saved['takenAt']);
      await mcp.call(tool, {...key(restored), 'taken': false});
      final baseline = await readDose();
      attempts = 0;
      proxy.beforeForward = (request) async {
        if (request.method != 'PUT' || ++attempts != 1) return;
        final prior = (await dav.getResourceForWrite(parent, href))!;
        await dav.putResource(
          parent,
          href,
          encodeIcalendar(
            prior.raw.replaceFirst('DURATION:PT30M', 'DURATION:PT20M'),
          ),
          ResourcePrecondition.existing(prior),
        );
      };
      await mcp.call(tool, {...key(baseline), 'taken': true}, 'conflict');
      proxy.beforeForward = null;
      expect(attempts, 1);
      expect(await readDose(), isNot(contains('takenAt')));

      final beforeRace = (await dav.getResourceForWrite(parent, href))!;
      var putSeen = false;
      proxy.afterForward = (request, response) async {
        if (request.uri.path != href.path) return;
        if (request.method == 'PUT' &&
            const [200, 201, 204].contains(response.statusCode)) {
          putSeen = true;
        }
        if (!putSeen || request.method != 'PROPFIND') return;
        proxy.afterForward = null;
        final prior = (await dav.getResourceForWrite(parent, href))!;
        await dav.putResource(
          parent,
          href,
          beforeRace.bytes,
          ResourcePrecondition.existing(prior),
        );
      };
      final raced = await mcp.call(tool, {
        ...key(await readDose()),
        'taken': true,
      });
      expect(raced['taken'], isFalse);
      expect(map(raced['event']), isNot(contains('takenAt')));

      final remarked = map(
        (await mcp.call(tool, {
          ...key(await readDose()),
          'taken': true,
        }))['event'],
      );
      final nextDay = tomorrow
          .add(const Duration(hours: 20))
          .toIso8601String()
          .substring(0, 19);
      final moved = await mcp.call('event_update', {
        ...key(remarked),
        'scope': 'only',
        'changes': {'start': nextDay},
      }, 'invalid_input');
      expect(
        moved['message'],
        allOf(contains('Isoprinosin'), contains('zrušte záznam')),
      );

      final beforeMove = (await dav.getResourceForWrite(parent, href))!;
      final document = beforeMove.parse();
      final calendarRoot = document.calendars.single;
      final occurrence = calendarRoot.components('VEVENT').last;
      final start = icalDateValue(tomorrow.add(const Duration(hours: 20)));
      final foreignMove = calendarRoot.replacing(
        occurrence,
        occurrence.setting('DTSTART', start),
      );
      await dav.putResource(
        parent,
        href,
        encodeIcalendar(
          document.replacing(calendarRoot, foreignMove).serialize(),
        ),
        ResourcePrecondition.existing(beforeMove),
      );
      final foreignClear = await mcp.call(tool, {
        ...key(await readDose()),
        'taken': false,
      });
      expect(foreignClear['taken'], isFalse);
      await undo(mcp, foreignClear);

      final planId = remarked['planId'];
      final deleted = await mcp.call(planEnd, {
        'planId': planId,
        'expectedRevision': 1,
        'deleteWhole': true,
      });
      expect(await dav.getResourceForWrite(parent, href), isNull);
      await undo(mcp, deleted);
      expect((await readDose())['takenAt'], remarked['takenAt']);
    },
  );

  test(
    'Isoprinosin keeps three taken records across a change on December 5',
    () async {
      final proxy = await DavTestProxy.start();
      final (profile, mcp, calendar) = await _session(proxy);
      final plan = isoprinosin(
        packs: const [
          MedicationPack(50, 2, [420, 720, 1140]),
          MedicationPack(50, 1, [420, 720, 1140], continuesPreviousPack: true),
        ],
        callLead: 4,
      );
      final created = await mcp.call(planSave, {
        'plan': _planInput(plan, calendar),
        'effectiveAt': '2026-12-02T19:00',
      });
      final stamp = DateTime.utc(2026, 12, 3, 11);
      final client = http.Client();
      addTearDown(client.close);
      final dav = connect(client, url: proxy.uri);
      final cache = await CalendarCache.open(profile.database);
      addTearDown(cache.close);
      await CalendarSync(cache, dav).run();
      final writer = EventWriter(cache, dav, plan.zone, now: () => stamp);
      final before = EventIndex(await cache.snapshot(), plan.zone)
          .window(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 4))
          .events
          .take(3)
          .toList();
      expect(before, hasLength(3));
      final firstUndo = (await writer.setMedicationDoseTaken(
        before.first.source!,
        true,
      ))!;
      await writer.undoMedicationDose(firstUndo);
      final restored = (await dav.getResourceForWrite(
        calendar,
        before.first.source!.resource.href,
      ))!;
      expect(restored.raw, before.first.source!.resource.raw);
      for (final event in before) {
        await writer.setMedicationDoseTaken(event.source!, true);
      }
      const cutoff = '2026-12-05T07:00';
      const through = '2026-12-05T06:59:59';
      final loaded = await mcp.call(planGet, {
        'planId': created['planId'],
        'at': through,
      });
      final records = map(loaded['doseRecords']);
      expect(records['packs'], [
        {'pack': 1, 'due': 7, 'taken': 3},
      ]);
      final saveInput = map(loaded['saveInput']);
      final refused = await mcp.call(planSave, {
        ...saveInput,
        'effectiveAt': '2026-12-03T07:00',
      }, 'taken_dose_at_cutoff');
      expect(refused['message'], contains('Isoprinosin 2 tbl'));
      final oldPlan = map(saveInput['plan']);
      final packs = maps(oldPlan['packs']);
      final changed = await mcp.call(planSave, {
        ...saveInput,
        'effectiveAt': cutoff,
        'plan': {
          ...oldPlan,
          'packs': [
            {...packs.first, 'unitsPerDose': 1},
            packs.last,
          ],
        },
      });
      final after = await mcp.call(planGet, {
        'planId': changed['planId'],
        'at': through,
      });
      final afterRecords = map(after['doseRecords']);
      expect(afterRecords['packs'], records['packs']);
      expect(
        maps(afterRecords['missing']).map((event) => event['start']),
        maps(records['missing']).map((event) => event['start']),
      );
      final events = maps(
        (await mcp.call('event_list', {
          'calendar': calendar.toString(),
          'from': '2026-12-02',
          'until': '2026-12-04',
        }))['events'],
      );
      expect(
        events.take(3).map((event) => event['takenAt']),
        List.filled(3, stamp.toIso8601String()),
      );
      expect(
        events.take(3).map((event) => event['title']),
        List.filled(3, '✓ Isoprinosin 2 tbl'),
      );
      await undo(mcp, changed);
    },
  );

  test(
    'one physical box keeps both dosing entries, counted stock and undo',
    () async {
      final proxy = await DavTestProxy.start();
      final (profile, mcp, calendar) = await _session(proxy);
      final cache = await CalendarCache.open(profile.database);
      await cache.setPreferences({'language': 'cs', 'dateFormats': 'language'});
      await cache.close();
      const start = '2026-12-02T18:00:00Z';
      const cutoff = '2026-12-06T09:00';
      const times = ['07:00', '12:00', '19:00'];
      const first = {'units': 50, 'unitsPerDose': 2, 'times': times};
      const second = {'units': 50, 'unitsPerDose': 1, 'times': times};
      const continuation = {...second, 'continuesPreviousPack': true};
      final common = {
        'name': 'Isoprinosin',
        'unitPreset': 'tbl',
        'calendar': calendar.toString(),
        'start': '2026-12-02T19:00',
        'timeZone': 'Europe/Prague',
        'callReminder': {'enabled': true, 'workingDays': 4, 'time': '08:00'},
      };
      final grouped = {
        ...common,
        'packs': [first, continuation],
      };
      final rejected = await mcp.call(planSave, {
        'plan': {
          ...common,
          'packs': [continuation],
        },
        'dryRun': true,
      }, 'invalid_input');
      expect(rejected['fieldProblem'], 'firstPackContinuation');
      final created = await mcp.call(planSave, {
        'planId': 'one-box-reference',
        'plan': grouped,
        'effectiveAt': start,
      });
      final summary = map(created['summary']);
      final packs = maps(summary['packs']);
      expect(
        packs.map(
          (entry) => (entry['entry'], entry['pack'], entry['doseCount']),
        ),
        [(1, 1, 25), (2, 1, 50)],
      );
      expect(packs.last['firstDose'], '2026-12-11T07:00:00');
      expect(summary['lastDose'], '2026-12-27T12:00:00');
      expect(summary['call'], '2026-12-18T08:00:00');
      expect(summary['splitDoses'], isEmpty);
      expect(summary['stock'], {'pack': 1, 'remainingUnits': 100});
      expect(summary['text'], contains('Změna dávkování v balení 1'));
      final events = await mcp.call('event_list', {
        'calendar': calendar.toString(),
        'from': '2026-12-02',
        'until': '2026-12-28',
      });
      final titles = maps(events['events']).map((event) => event['title']);
      expect(
        titles.where((title) => title == 'Isoprinosin 2 tbl'),
        hasLength(25),
      );
      expect(
        titles.where((title) => title == 'Isoprinosin 1 tbl'),
        hasLength(50),
      );
      final hrefs = (created['hrefs'] as List).cast<String>();
      final raw = await _raw(mcp, hrefs);
      final descriptions = _notes(raw.values);
      expect(descriptions['Isoprinosin 2 tbl'], {
        'Od pá 11. 12. 2026 07:00 1 tbl na dávku',
      });
      expect(descriptions['Isoprinosin 1 tbl'], {
        '1. balení končí ne 27. 12. 2026 12:00',
      });
      expect(descriptions['Zavolat o další balení: Isoprinosin'], {
        'Poslední dávka ne 27. 12. 2026 12:00',
      });
      final loaded = await mcp.call(planGet, {
        'href': hrefs.first,
        'at': cutoff,
      });
      expect(map(loaded['summary'])['stock'], {
        'pack': 1,
        'remainingUnits': 78,
      });
      final saveInput = map(loaded['saveInput']);
      expect(
        maps(map(saveInput['plan'])['packs']).last['continuesPreviousPack'],
        true,
      );
      final changed = await mcp.call(planSave, {
        ...saveInput,
        'effectiveAt': cutoff,
        'remainingUnits': 40,
      });
      final afterChange = map(changed['summary']);
      expect(afterChange['stock'], {'pack': 1, 'remainingUnits': 40});
      expect(maps(afterChange['packs']).map((entry) => entry['doseCount']), [
        0,
        40,
      ]);
      expect(
        maps(afterChange['packs']).last['firstDose'],
        '2026-12-06T12:00:00',
      );
      expect(afterChange['lastDose'], '2026-12-19T12:00:00');
      final changedNotes = _notes(
        (await _raw(mcp, (changed['hrefs'] as List).cast<String>())).values,
      );
      expect(changedNotes['Isoprinosin 1 tbl'], {
        '1. balení končí so 19. 12. 2026 12:00',
      });
      final adjusted = await mcp.call(planGet, {
        'planId': created['planId'],
        'at': cutoff,
      });
      expect(map(adjusted['summary'])['stock'], afterChange['stock']);
      await undo(mcp, changed);
      expect(await _raw(mcp, hrefs), raw);
      final ended = await mcp.call(planEnd, {
        'planId': created['planId'],
        'expectedRevision': 1,
        'effectiveAt': cutoff,
      });
      expect(
        (await mcp.call(planGet, {'planId': created['planId']}))['ended'],
        true,
      );
      await undo(mcp, ended);
      expect(await _raw(mcp, hrefs), raw);
      await undo(mcp, created);
      await mcp.call(planGet, {'planId': created['planId']}, 'not_found');

      final original = await mcp.call(planSave, {
        'planId': 'reference-two-boxes',
        'plan': {
          ...common,
          'packs': [first, second],
        },
        'effectiveAt': start,
      });
      final oldHrefs = (original['hrefs'] as List).cast<String>();
      final originalRaw = await _raw(mcp, oldHrefs);
      final converted = await mcp.call(planSave, {
        'planId': original['planId'],
        'expectedRevision': 1,
        'plan': grouped,
        'effectiveAt': cutoff,
      });
      expect(converted['revision'], 2);
      final convertedSummary = map(converted['summary']);
      expect(
        maps(convertedSummary['packs'])
            .map((entry) => (entry['pack'], entry['doseCount'])),
        [(1, 14), (1, 50)],
      );
      expect(convertedSummary['stock'], {'pack': 1, 'remainingUnits': 78});
      final convertedNotes = _notes(
        (await _raw(mcp, (converted['hrefs'] as List).cast<String>())).values,
      );
      expect(convertedNotes['Isoprinosin 2 tbl'], {
        '1. balení končí čt 10. 12. 2026 19:00',
        'Od pá 11. 12. 2026 07:00 1 tbl na dávku',
      });
      expect(convertedNotes['Isoprinosin 1 tbl'], {
        '1. balení končí ne 27. 12. 2026 12:00',
      });
      await undo(mcp, converted);
      expect(await _raw(mcp, oldHrefs), originalRaw);
      await undo(mcp, original);
      await mcp.call(planGet, {'planId': original['planId']}, 'not_found');
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'planner round-trips both form reference plans and undoes every operation',
    () async {
      final proxy = await DavTestProxy.start();
      final (profile, mcp, calendar) = await _session(proxy);
      final cache = await CalendarCache.open(profile.database);
      await cache.setPreferences({'language': 'cs', 'dateFormats': 'system'});
      await cache.close();
      final clock = medicationNow.toIso8601String();
      final cz = await medicationTextFor(
        const CalendarPreferences({'language': 'cs'}),
        profile.environment,
      );
      final prague = await extendLinuxZone(tz.getLocation('Europe/Prague'));
      tz.timeZoneDatabase.locations[prague.name] = prague;
      final cases = [
        (
          isoprinosin(contacts: true),
          'reference-isoprinosin',
          [25, 50],
          '2026-12-17T08:00:00',
        ),
        (
          MedicationPlan(
            name: 'Imunor',
            unit: 'vial',
            unitPreset: MedicationUnit.vial,
            start: DateTime.utc(2026, 12, 3, 6, 30),
            zone: prague,
            packs: const [
              MedicationPack(4, 1, [390], weekdays: [1, 4], notes: 'Nalačno'),
              MedicationPack(4, 1, [390], weekdays: [1]),
            ],
          ),
          'reference-imunor',
          [4, 4],
          '2027-01-04T08:00:00',
        ),
      ];

      for (final (plan, id, counts, call) in cases) {
        final input = {
          'plan': _planInput(plan, calendar),
          'planId': id,
          'effectiveAt': clock,
        };
        final dry = await mcp.call(planSave, {...input, 'dryRun': true});
        expect(dry['dryRun'], true);
        expect(dry.containsKey('changeId'), false);
        expect(map(dry['summary'])['call'], call);
        expect(
          maps(map(dry['summary'])['packs']).map((pack) => pack['doseCount']),
          counts,
        );
        await mcp.call(planGet, {'planId': id}, 'not_found');

        final created = await mcp.call(planSave, input);
        expect(created['summary'], dry['summary']);
        expect(maps(created['changes']).map((step) => step['action']).toSet(), {
          'create',
        });
        final hrefs = (created['hrefs'] as List).cast<String>();
        final exported = await mcp.call('calendar_export', {
          'calendar': calendar.toString(),
        });
        final reimported = await mcp.call('calendar_import', {
          'calendar': calendar.toString(),
          'ics': exported['ics'],
          'on_conflict': 'update',
        });
        expect(reimported['imported'], 0);
        expect(reimported['skippedPlanEvents'], hrefs.length);
        final cold = await McpProcess.start(profile);
        await cold.initialize();
        final description = await cold.call(planGet, {
          'href': hrefs.last,
          'at': clock,
        });
        expect(description['planId'], id);
        expect(description['revision'], 1);
        expect(description['ended'], false);
        expect(description['calendar'], calendar.toString());
        expect(map(description['saveInput'])['plan'], input['plan']);
        expect(map(description['summary'])['call'], call);
        expect(map(description['summary'])['stock'], {
          'pack': 1,
          'remainingUnits': plan.packs.first.units,
        });

        final raw = await _raw(mcp, hrefs);
        final formChange = MedicationChange.save(
          plan,
          calendar,
          previewMedication(
            plan,
            usage: const MedicationUsage(),
            now: medicationNow,
          ),
          cz,
          id: id,
        );
        expect(raw.length, formChange.drafts.length);
        for (final draft in formChange.drafts) {
          final uid = medicationSeriesUid(draft);
          final actual = raw[calendar.resolve('$uid.ics').toString()]!;
          final expected = newCalendarEvent(
            draft,
            uid,
            medicationNow,
            prague,
          ).serialize();
          final actualMaster = IcalDocument.parse(actual).calendars.single
              .components('VEVENT')
              .single;
          expect(
            actualMaster.property(medicationWriteProperty)?.text,
            medicationWriteToken(formChange),
          );
          expect(_normalized(actual), _normalized(expected));
        }

        final updatedInput = map(description['saveInput']);
        final desktopCache = await CalendarCache.open(profile.database);
        await desktopCache.beginMedicationWrite(
          id,
          plan.name,
          'desktop-intent',
          'pending',
        );
        await desktopCache.close();
        await mcp.call(planSave, updatedInput, 'medication_write_pending');
        final runningCache = await CalendarCache.open(profile.database);
        await runningCache.discardMedicationWrite(id, 'desktop-intent');
        await runningCache.close();

        final update = await mcp.call(planSave, {
          ...updatedInput,
          'plan': {...map(updatedInput['plan']), 'person': 'Eva'},
          'effectiveAt': '2026-12-06T09:00',
          'remainingUnits': 2.5,
        });
        expect(update['revision'], 2);
        expect(update['changeId'], isA<String>());
        await mcp.call(planSave, updatedInput, 'conflict');
        await mcp.call(planEnd, {
          'planId': id,
          'expectedRevision': 1,
        }, 'conflict');
        await undo(mcp, update);
        expect(await _raw(mcp, hrefs), raw);

        final end = await mcp.call(planEnd, {
          'planId': id,
          'expectedRevision': 1,
          'effectiveAt': '2026-12-06T09:00',
        });
        expect(end['ended'], true);
        final ended = await mcp.call(planGet, {
          'planId': id,
          'at': '2026-12-06T09:00',
        });
        expect(ended['ended'], true);
        expect(ended['revision'], 2);
        expect((ended['hrefs'] as List).length, lessThan(hrefs.length));
        expect(map(ended['summary'])['noFuture'], true);
        expect(map(ended['summary'])['call'], isNull);
        final kept = map(
          (await mcp.call(planGet, {
            'planId': id,
            'at': '2026-12-01T00:00',
          }))['summary'],
        );
        expect(kept['noFuture'], false);
        expect(kept['call'], isNull);
        final keptLastDoses = [
          for (final pack in maps(kept['packs'])) pack['lastDose'] as String,
        ];
        expect(keptLastDoses, isNotEmpty);
        expect(
          keptLastDoses.where(
            (last) => last.compareTo('2026-12-06T09:00') >= 0,
          ),
          isEmpty,
        );
        await undo(mcp, end);
        expect(await _raw(mcp, hrefs), raw);

        final whole = {
          'planId': id,
          'expectedRevision': 1,
          'effectiveAt': '2026-12-06T09:00',
          'deleteWhole': true,
        };
        final deleted = await mcp.call(planEnd, whole);
        expect(deleted['hrefs'], isEmpty);
        await mcp.call(planGet, {'planId': id}, 'not_found');
        await undo(mcp, deleted);
        expect(await _raw(mcp, hrefs), raw);
        final repeated = await mcp.call(planEnd, whole);
        expect(repeated['hrefs'], isEmpty);
        expect(repeated['changeId'], isNot(deleted['changeId']));
        await undo(mcp, repeated);
        await undo(mcp, created);
        await mcp.call(planGet, {'planId': id}, 'not_found');
        final recreated = await mcp.call(planSave, input);
        expect(recreated['hrefs'], unorderedEquals(hrefs));
        expect(recreated['changeId'], isNot(created['changeId']));
        await undo(mcp, recreated);
      }
      await _noPrivateIntents(profile);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test('a historical forecast uses the requested as-of date', () async {
    final proxy = await DavTestProxy.start();
    final (_, mcp, calendar) = await _session(proxy);
    const at = '2025-02-04T06:00:00Z';
    final saved = await mcp.call(planSave, {
      'effectiveAt': at,
      'plan': {
        'name': 'Historical medication fixture',
        'calendar': calendar.toString(),
        'start': '2025-02-04T07:00',
        'packs': [
          {
            'units': 20,
            'unitsPerDose': 1,
            'times': ['07:00'],
          },
        ],
      },
    });
    final id = saved['planId'];
    final historical = await mcp.call(planGet, {'planId': id, 'at': at});
    expect(map(historical['summary'])['call'], map(saved['summary'])['call']);
    final today = await mcp.call(planGet, {'planId': id});
    expect(map(today['summary'])['noFuture'], true);
    await undo(mcp, saved);
  });

  test(
    'a verification failure resumes in its original journal entry',
    () async {
      final proxy = await DavTestProxy.start();
      final (profile, mcp, calendar) = await _session(proxy);
      final request = {'plan': _planInput(isoprinosin(), calendar)};
      Uri? verifying;
      var puts = 0;
      proxy.afterForward = (incoming, response) {
        if (incoming.method == 'PUT' && ++puts == 2) verifying = incoming.uri;
      };
      proxy.reject = (incoming) {
        if (incoming.method != 'GET' || incoming.uri != verifying) return null;
        verifying = null;
        return 503;
      };
      final uncertain = await mcp.call(planSave, request, 'partial_write');
      proxy.afterForward = null;
      proxy.reject = null;
      expect(uncertain['planId'], isA<String>());
      expect(uncertain['effectiveAt'], isA<String>());
      expect(uncertain['present'], hasLength(2));
      expect(maps(uncertain['changes']).map((step) => step['state']), [
        'applied',
        'uncertain',
      ]);
      final repeated = await mcp.call(
        planSave,
        request,
        'medication_write_pending',
      );
      expect(repeated['planId'], uncertain['planId']);
      expect(repeated['effectiveAt'], uncertain['effectiveAt']);
      expect(repeated['changeId'], uncertain['changeId']);
      final pendingPlan = await mcp.call(planGet, {
        'planId': uncertain['planId'],
      });
      expect(
        map(pendingPlan['pendingWrite'])['changeId'],
        uncertain['changeId'],
      );

      final restarted = await McpProcess.start(profile);
      await restarted.initialize();
      final repair = await restarted.call(planSave, {
        ...request,
        'planId': uncertain['planId'],
        'effectiveAt': uncertain['effectiveAt'],
      });
      expect(repair['changeId'], uncertain['changeId']);
      expect(repair['hrefs'], hasLength(7));
      expect(
        maps(repair['changes']).every((step) => step['state'] == 'applied'),
        true,
      );
      final id = repair['planId'] as String;
      final original = await _raw(
        restarted,
        (repair['hrefs'] as List).cast<String>(),
      );
      final change = {
        'planId': id,
        'expectedRevision': 1,
        'plan': {...map(request['plan']), 'person': 'Eva'},
      };
      var lost = false;
      proxy.responseStatus = (incoming, response) {
        if (!lost && incoming.method == 'PUT' && response.statusCode == 201) {
          lost = true;
          return 503;
        }
        return null;
      };
      final uncertainChange = await restarted.call(
        planSave,
        change,
        'partial_write',
      );
      proxy.responseStatus = null;
      expect(uncertainChange['changeId'], isNot(repair['changeId']));
      await restarted.call(planSave, change, 'medication_write_pending');
      final other = await restarted.call(planEnd, {
        'planId': id,
        'expectedRevision': 1,
        'effectiveAt': '2026-12-06T09:00',
      }, 'medication_write_pending');
      expect(other['changeId'], uncertainChange['changeId']);
      final finished = await restarted.call(planSave, {
        ...change,
        'effectiveAt': uncertainChange['effectiveAt'],
      });
      expect(finished['changeId'], uncertainChange['changeId']);
      expect(finished['revision'], 2);
      await undo(restarted, finished);
      expect(await _raw(restarted, original.keys.toList()), original);
      await undo(restarted, repair);
      await restarted.call(planGet, {'planId': repair['planId']}, 'not_found');
      await _noPrivateIntents(profile);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'a 412 rolls back series truncation and deletion as compensation',
    () async {
      final proxy = await DavTestProxy.start();
      final (profile, mcp, calendar) = await _session(proxy);
      final plan = isoprinosin();
      final cutoff = plan.instant(DateTime.utc(2026, 12, 6, 9))!;
      const id = 'rollback-plan';
      final saved = await mcp.call(planSave, {
        'planId': id,
        'plan': _planInput(plan, calendar),
      });
      final hrefs = (saved['hrefs'] as List).cast<String>();
      final initial = await _raw(mcp, hrefs);
      final history = MedicationHistory.find(
        CalendarSnapshot(
          [CalendarInfo(href: calendar, name: '')],
          [
            for (final entry in initial.entries)
              CalendarResource(
                calendar: calendar,
                href: Uri.parse(entry.key),
                etag: '"fixture"',
                raw: entry.value,
              ),
          ],
        ),
        id,
      )!;
      final shape = [
        for (final record in history.records)
          record.endAt(record.resource, cutoff, medicationNow),
      ];
      final updateIndex = shape.indexWhere((raw) => raw != null);
      final deleteIndex = shape.indexWhere((raw) => raw == null);
      final rejectIndex =
          (updateIndex > deleteIndex ? updateIndex : deleteIndex) + 1;
      expect(rejectIndex, lessThan(history.records.length));
      final rejectedPath = history.records[rejectIndex].resource.href.path;
      proxy.reject = (request) =>
          (request.method == 'PUT' || request.method == 'DELETE') &&
              request.uri.path == rejectedPath
          ? 412
          : null;

      final failure = await mcp.call(planEnd, {
        'planId': id,
        'expectedRevision': 1,
        'effectiveAt': cutoff.toIso8601String(),
      }, 'conflict');
      proxy.reject = null;
      expect(failure['rolledBack'], true);
      final compensation = maps(failure['changes']);
      expect(
        compensation.where((step) => step['action'] == 'update'),
        hasLength(greaterThanOrEqualTo(2)),
      );
      expect(
        compensation.where((step) => step['action'] == 'delete'),
        isNotEmpty,
      );
      expect(
        compensation.where((step) => step['action'] == 'create'),
        isNotEmpty,
      );
      expect(await _raw(mcp, hrefs), initial);
      await undo(mcp, saved);
      await _noPrivateIntents(profile);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Map<String, Object?> _planInput(MedicationPlan plan, Uri calendar) =>
    medicationPlanJson(plan, calendar);

Future<(McpProfile, McpProcess, Uri)> _session(DavTestProxy proxy) async {
  final profile = await McpProfile.create(proxy.uri);
  final mcp = await McpProcess.start(profile);
  await mcp.initialize();
  final response = await mcp.call('calendar_create', {
    'name': 'Planner Integration',
  });
  final calendar = Uri.parse(map(response['calendar'])['href']! as String);
  final client = http.Client();
  addTearDown(client.close);
  addTearDown(() async {
    final deleted = await client.delete(
      testDav.resolve(calendar.path),
      headers: {'Authorization': basicAuthorization()},
    );
    expect(deleted.statusCode, 204);
  });
  return (profile, mcp, calendar);
}

Map<String, Set<String>> _notes(Iterable<String> resources) {
  final notes = <String, Set<String>>{};
  for (final content in resources) {
    for (final event in IcalDocument.parse(
      content,
    ).calendars.single.components('VEVENT')) {
      notes
          .putIfAbsent(event.property('SUMMARY')!.text, () => {})
          .add(event.property('DESCRIPTION')!.text);
    }
  }
  return notes;
}

Future<Map<String, String>> _raw(McpProcess mcp, List<String> hrefs) async => {
  for (final href in hrefs)
    href:
        (await mcp.call('event_get', {'href': href, 'raw': true}))['icalendar']
            as String,
};

String _normalized(String raw) {
  final document = IcalDocument.parse(raw);
  final root = document.calendars.single;
  return document
      .replacing(
        root,
        root.withChildren([
          for (final node in root.children)
            if (node is IcalComponent && node.name == 'VEVENT')
              node
                  .setting('DTSTAMP', null)
                  .setting('CREATED', null)
                  .setting('LAST-MODIFIED', null)
                  .setting(medicationWriteProperty, null)
            else
              node,
        ]),
      )
      .serialize()
      .replaceAll('\r\n', '\n');
}

Future<void> _noPrivateIntents(McpProfile profile) async {
  final path = Directory('${profile.appDirectory}/mcp')
      .listSync()
      .singleWhere((entry) => entry.path.endsWith('-cache.sqlite'))
      .path;
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    expect(db.select('SELECT * FROM medication_write'), isEmpty);
  } finally {
    db.close();
  }
}
