import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/event_writer.dart';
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
