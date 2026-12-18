import 'dart:async';
import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/platform/calendar_control.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'fixtures.dart';
import 'mcp_support.dart';

void main() {
  final binary = Platform.environment['EASYCALENDAR_MCP_TEST_DESKTOP'];
  setUpAll(zones.initializeTimeZones);

  test(
    'reminders preserve snoozes, end a series, and record a dose',
    () async {
      final proxy = await DavTestProxy.start();
      final profile = await McpProfile.create(proxy.uri, seedAccount: false);
      final remote = http.Client();
      addTearDown(remote.close);
      final dav = connect(remote, url: testDav);
      final home = connect(remote, url: proxy.uri);
      final name = 'Reminder test ${DateTime.now().microsecondsSinceEpoch}';
      final calendar = (await home.createCalendar(name)).href;
      final otherCalendar = testDav.resolve(calendar.path);
      addTearDown(() async {
        final response = await remote.delete(
          otherCalendar,
          headers: {'Authorization': basicAuthorization()},
        );
        expect(response.statusCode, 204);
      });

      await Directory(profile.appDirectory).create();
      await profile.run('chmod', ['700', profile.appDirectory]);
      final cache = await CalendarCache.open(profile.database);
      await cache.setPreferences({
        'lastCalendar': calendar.toString(),
        'timedReminders': '[]',
        'language': 'en',
      });
      await cache.close();
      await profile.startDisplay();
      final sound = File(path.join(profile.directory.path, 'reminder-sound'));
      final soundLog = File(path.join(profile.data, 'reminder-sound.log'));
      await sound.writeAsString(
        '#!/bin/sh\nprintf "%s\\n" "\$*" >> "\$XDG_DATA_HOME/reminder-sound.log"\n',
      );
      await profile.run('chmod', ['700', sound.path]);
      profile.environment['EASYCALENDAR_REMINDER_SOUND'] = sound.path;
      final evidence = Directory(
        Platform.environment['EASYCALENDAR_REMINDER_TEST_EVIDENCE'] ??
            profile.directory.path,
      );
      await evidence.create(recursive: true);
      final service = await profile.start(binary!, [
        '--reminders',
      ], errorLog: File(path.join(evidence.path, 'service.log')));
      unawaited(service.stdout.drain<void>());
      final private = path.join(profile.appDirectory, 'reminders');
      final reminderDatabase = path.join(private, 'cache.sqlite');
      final markDatabase = path.join(private, 'state.sqlite');
      await profile.waitFor(() => profile.hasOwner(reminderAppId));
      expect(await profile.windows(), isEmpty);
      expect(await soundLog.exists(), isFalse);
      final desktop = await profile.start(
        binary,
        [],
        errorLog: File(path.join(evidence.path, 'calendar.log')),
      );
      unawaited(desktop.stdout.drain<void>());
      await profile.signInDesktop();
      await profile.waitFor(
        () async =>
            (await profile.windows()).isNotEmpty &&
            _rows(
              reminderDatabase,
              'SELECT href FROM calendar WHERE href = ?',
              [calendar.toString()],
            ).isNotEmpty,
        timeout: const Duration(seconds: 15),
        reason: 'The service did not sync after desktop account setup',
      );
      final window = (await profile.windows()).single;
      await profile.sendKeys(['Control_L+n'], focus: window.id);
      await profile.sendKeys([...'windowwrite'.split(''), 'Return']);
      bool containsWindowWrite(String database) => _rows(
        database,
        'SELECT href FROM resource WHERE calendar = ? AND instr(CAST(raw AS TEXT), ?) > 0',
        [calendar.toString(), 'windowwrite'],
      ).isNotEmpty;
      try {
        await profile.waitFor(
          () async => containsWindowWrite(profile.database),
          reason:
              'The keyboard did not create an event in the desktop calendar',
        );
      } catch (_) {
        await _capture(profile, evidence, 'desktop-write-failed');
        rethrow;
      }
      await profile.waitFor(
        () async => containsWindowWrite(reminderDatabase),
        reason: 'The service did not see the desktop write over Sync',
      );

      final mcp = await McpProcess.start(profile);
      await mcp.initialize();
      final zone = tz.getLocation('Europe/Prague');
      final start = wallIn(
        DateTime.now().add(const Duration(seconds: 22)),
        zone,
      );
      final event = await mcp.call('event_create', {
        'calendar': calendar.toString(),
        'title': 'A synthetic reminder',
        'start': start.toIso8601String().substring(0, 19),
        'reminders': [
          {'secondsBefore': 0},
        ],
      });
      final eventHref = changedHref(event);
      await profile.waitFor(
        () async => _rows(
          reminderDatabase,
          'SELECT href FROM resource WHERE href = ?',
          [eventHref],
        ).isNotEmpty,
        reason: 'The service did not see the MCP write over Sync',
      );
      expect(
        (await profile.windows()).where((entry) => entry.width == 440),
        isEmpty,
      );
      final idleBefore = await _footprint(service.pid);
      await Future<void>.delayed(const Duration(seconds: 10));
      final idleAfter = await _footprint(service.pid);
      stdout.writeln(
        'Idle reminders: ${idleAfter.memory}, ${idleAfter.ticks - idleBefore.ticks}'
        ' CPU ticks over 10 seconds',
      );
      await profile.waitFor(
        () async => await _card(profile) != null,
        timeout: const Duration(seconds: 42),
        reason: 'No card appeared at the synthetic event trigger',
      );
      final firstCard = (await _card(profile))!;
      expect(firstCard.x, 824);
      expect(firstCard.y, 16);
      expect(firstCard.focused, isFalse);
      expect(
        (await profile.windows())
            .singleWhere((entry) => entry.id == window.id)
            .focused,
        isTrue,
      );
      await profile.waitFor(() async => await soundLog.exists());
      expect(await soundLog.readAsLines(), ['-i message-new-instant']);
      await _capture(profile, evidence, 'ordinary-card');

      final owner = await _owner(profile);
      expect(owner, isNotNull);
      await _control(profile, 'RestartWhenIdle');
      await _control(profile, 'Focus');
      await profile.waitFor(
        () async => (await _card(profile))?.focused == true,
        reason: 'The D-Bus Focus command did not focus the card',
      );
      expect(await _owner(profile), owner);
      await profile.sendKeys(['1']);
      await profile.waitFor(
        () async =>
            _rows(
              markDatabase,
              'SELECT disposition FROM reminder_state WHERE key LIKE ?',
              ['%$eventHref%'],
            ).singleOrNull?['disposition'] ==
            'snoozed',
        reason: 'The focused card did not persist its keyboard snooze',
      );
      final before = _rows(
        markDatabase,
        'SELECT snoozed_until FROM reminder_state WHERE key LIKE ?',
        ['%$eventHref%'],
      ).single['snoozed_until'];
      await profile.waitFor(
        () async => switch ((await _card(profile))?.height) {
          final int height when height < firstCard.height => true,
          _ => false,
        },
        reason: 'The card did not shrink to its undo strip',
      );
      await _capture(profile, evidence, 'undo-strip');
      await profile.waitFor(
        () async {
          final current = await _owner(profile);
          return current != null && current != owner;
        },
        timeout: const Duration(seconds: 12),
        reason: 'The service did not restart after the undo strip closed',
      );
      expect(await _card(profile), isNull);
      expect(
        _rows(
          markDatabase,
          'SELECT snoozed_until FROM reminder_state WHERE key LIKE ?',
          ['%$eventHref%'],
        ).single['snoozed_until'],
        before,
      );
      await profile.run(binary, ['--reminders']);
      await profile.waitFor(
        () async => (await _card(profile))?.focused == true,
        reason: 'A second start did not focus the preview',
      );
      await _capture(profile, evidence, 'upcoming-preview');
      await profile.sendKeys(['Escape']);
      await profile.waitFor(
        () async => await _card(profile) == null,
        reason: 'Escape did not close the preview',
      );
      expect(
        _rows(
          markDatabase,
          'SELECT snoozed_until FROM reminder_state WHERE key LIKE ?',
          ['%$eventHref%'],
        ).single['snoozed_until'],
        before,
      );
      expect(await soundLog.readAsLines(), hasLength(1));

      final recurring = await mcp.call('event_create', {
        'calendar': calendar.toString(),
        'title': 'Recurring synthetic reminder',
        'start': wallIn(
          DateTime.now().subtract(const Duration(seconds: 5)),
          zone,
        ).toIso8601String().substring(0, 19),
        'repeat': {'preset': 'daily', 'count': 5},
        'reminders': [
          {'secondsBefore': 0},
        ],
      });
      final seriesPath = Uri.parse(changedHref(recurring)).path;
      final seriesHref = testDav.resolve(seriesPath);
      final original = (await dav.getResourceForWrite(
        otherCalendar,
        seriesHref,
      ))!;
      await profile.waitFor(
        () async => await _card(profile) != null,
        reason: 'The recurring reminder did not become due',
      );
      await _control(profile, 'Focus');
      await profile.waitFor(
        () async => (await _card(profile))?.focused == true,
      );
      final seriesCardHeight = (await _card(profile))!.height;
      await _capture(profile, evidence, 'recurring-card');
      await profile.sendKeys(['Shift_L+Return']);
      await profile.waitFor(
        () async => (await dav.getResourceForWrite(
          otherCalendar,
          seriesHref,
        ))!.raw.contains('RRULE:FREQ=DAILY;COUNT=1'),
        reason: 'Shift+Enter did not end the series on the server',
      );
      await profile.waitFor(
        () async => _rows(
          profile.database,
          'SELECT href FROM resource WHERE href LIKE ? AND instr(CAST(raw AS TEXT), ?) > 0',
          ['%$seriesPath', 'RRULE:FREQ=DAILY;COUNT=1'],
        ).isNotEmpty,
        reason: 'The desktop did not refresh after the series ended',
      );
      await profile.sendKeys(['Control_L+z']);
      await profile.waitFor(
        () async =>
            (await dav.getResourceForWrite(otherCalendar, seriesHref))?.raw ==
            original.raw,
        reason: 'Ctrl+Z did not restore the series on the server',
      );
      Future<bool> seriesDisposition(String disposition) async =>
          _rows(
            markDatabase,
            'SELECT disposition FROM reminder_state WHERE key LIKE ?',
            ['%$seriesPath%'],
          ).singleOrNull?['disposition'] ==
          disposition;
      await profile.waitFor(() async {
        final restored = await _card(profile);
        return restored != null &&
            restored.height >= seriesCardHeight &&
            await seriesDisposition('shown');
      }, reason: 'Undo did not bring the recurring reminder back to the card');
      await profile.sendKeys(['Return']);
      await profile.waitFor(() => seriesDisposition('dismissed'));
      final soundsBeforeDose = (await soundLog.readAsLines()).length;

      final doseTime = wallIn(DateTime.now(), zone).toIso8601String();
      final doseStart = '${doseTime.substring(0, 16)}:00';
      final saved = await mcp.call('medication_plan_save', {
        'effectiveAt': doseStart,
        'plan': {
          'calendar': calendar.toString(),
          'name': 'Sample dose',
          'start': doseStart,
          'timeZone': zone.name,
          'packs': [
            {
              'units': 1,
              'unitsPerDose': 1,
              'times': [doseTime.substring(11, 16)],
            },
          ],
          'callReminder': {'enabled': false},
        },
      });
      final dosePath = Uri.parse(changedHref(saved)).path;
      final doseHref = testDav.resolve(dosePath);
      final dose = (await dav.getResourceForWrite(otherCalendar, doseHref))!;
      final now = DateTime.now();
      final alarms = scheduleReminders(
        CalendarSnapshot(
          [CalendarInfo(href: otherCalendar, name: name)],
          [dose],
        ),
        zone,
        from: now.subtract(const Duration(hours: 2)),
        until: now.add(const Duration(hours: 1)),
      );
      expect(alarms.single.isDose, isTrue);
      expect(alarms.single.trigger.isAfter(now), isFalse);
      await profile.waitFor(
        () async => _rows(
          reminderDatabase,
          'SELECT href FROM resource WHERE href LIKE ?',
          ['%$dosePath'],
        ).isNotEmpty,
        reason: 'The service did not sync the MCP dose',
      );
      try {
        await profile.waitFor(
          () async =>
              await _card(profile) != null &&
              (await soundLog.readAsLines()).length == soundsBeforeDose + 1,
          reason: 'A new unrecorded dose did not become due',
        );
      } catch (_) {
        stdout.writeln(
          'Dose disposition: ${_rows(markDatabase, 'SELECT disposition FROM reminder_state WHERE key LIKE ?', ['%$dosePath%']).map((row) => row['disposition']).toList()} · Sound calls: ${(await soundLog.readAsLines()).length}',
        );
        await _capture(profile, evidence, 'dose-card-failed');
        rethrow;
      }
      await _capture(profile, evidence, 'dose-card');
      await _control(profile, 'Focus');
      await profile.waitFor(
        () async => (await _card(profile))?.focused == true,
        reason: 'The D-Bus Focus command did not focus the dose',
      );
      await profile.sendKeys(['Return']);
      bool taken(String value) => value.contains('SUMMARY:✓ Sample dose');
      await profile.waitFor(
        () async => taken(
          (await dav.getResourceForWrite(otherCalendar, doseHref))!.raw,
        ),
        reason: 'The second CalDAV client did not see the dose record',
      );
      final second = (await dav.getResourceForWrite(otherCalendar, doseHref))!;
      expect(second.raw, isNot(contains('BEGIN:VALARM')));
      await profile.waitFor(
        () async =>
            _rows(
              profile.database,
              'SELECT etag FROM resource WHERE href = ?',
              [proxy.uri.resolve(dosePath).toString()],
            ).singleOrNull?['etag'] ==
            second.etag,
        reason:
            'The calendar window did not see the service dose write over Sync',
      );
      final undoStarted = Completer<void>();
      final rejectUndo = Completer<void>();
      addTearDown(() {
        if (!rejectUndo.isCompleted) rejectUndo.complete();
      });
      bool doseWrite(HttpRequest request) =>
          request.method == 'PUT' && request.uri.path == dosePath;
      proxy.beforeForward = (request) async {
        if (doseWrite(request) && !undoStarted.isCompleted) {
          undoStarted.complete();
          await rejectUndo.future;
        }
      };
      final undoRejected = Completer<void>();
      proxy.reject = (request) {
        if (!doseWrite(request) || undoRejected.isCompleted) return null;
        undoRejected.complete();
        return 503;
      };
      await profile.sendKeys(['Control_L+z']);
      await undoStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(seconds: 7));
      expect(await _card(profile), isNotNull);
      rejectUndo.complete();
      await undoRejected.future.timeout(const Duration(seconds: 5));
      await profile.waitFor(() async {
        final stored = (await dav.getResourceForWrite(
          otherCalendar,
          doseHref,
        ))!;
        if (!taken(stored.raw)) return true;
        if ((await _card(profile))?.focused != true) return false;
        await profile.sendKeys(['Control_L+z']);
        return false;
      }, reason: 'Undo did not remain available after a slow failure');
      proxy.beforeForward = null;
      proxy.reject = null;
      await profile.sendKeys(['Control_L+q'], focus: window.id);
      expect(await desktop.exitCode.timeout(const Duration(seconds: 5)), 0);
      expect(await profile.hasOwner(reminderAppId), isTrue);
      expect(await _card(profile), isNotNull);
      await _control(profile, 'Quit');
      expect(await service.exitCode.timeout(const Duration(seconds: 5)), 0);

      final syncStarted = Completer<void>();
      final releaseSync = Completer<void>();
      final retryStarted = Completer<void>();
      final firstFailure = Stopwatch();
      addTearDown(() {
        if (!releaseSync.isCompleted) releaseSync.complete();
      });
      proxy.beforeForward = (request) async {
        if (!syncStarted.isCompleted) {
          syncStarted.complete();
          await releaseSync.future;
        } else if (firstFailure.elapsed >= const Duration(seconds: 10) &&
            !retryStarted.isCompleted) {
          retryStarted.complete();
        }
      };
      proxy.reject = (request) {
        if (firstFailure.isRunning) return null;
        firstFailure.start();
        return 503;
      };
      final cached = await profile.start(binary, ['--reminders']);
      unawaited(cached.stdout.drain<void>());
      await syncStarted.future.timeout(const Duration(seconds: 5));
      await profile.waitFor(
        () async => await _card(profile) != null,
        reason: 'Startup waited for CalDAV before showing a cached reminder',
      );
      releaseSync.complete();
      await retryStarted.future.timeout(const Duration(seconds: 21));
      proxy.beforeForward = null;
      proxy.reject = null;

      final settings = await CalendarCache.open(profile.database);
      await settings.setPreferences({'remindersEnabled': 'false'});
      await settings.close();
      await _control(profile, 'Quit');
      expect(await cached.exitCode.timeout(const Duration(seconds: 5)), 0);
      final disabled = await profile.start(binary, ['--reminders']);
      unawaited(disabled.stdout.drain<void>());
      expect(await disabled.exitCode.timeout(const Duration(seconds: 5)), 0);
      expect(await _card(profile), isNull);
    },
    skip: binary == null
        ? 'Set EASYCALENDAR_MCP_TEST_DESKTOP to the Linux release executable.'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

List<Row> _rows(String filename, String sql, [List<Object?> args = const []]) {
  if (!File(filename).existsSync()) return [];
  final db = sqlite3.open(filename, mode: OpenMode.readOnly);
  try {
    db.execute('PRAGMA busy_timeout = 1000');
    return db.select(sql, args).toList();
  } on SqliteException catch (error) {
    if (error.resultCode == 1 || error.resultCode == 5) return [];
    rethrow;
  } finally {
    db.close();
  }
}

Future<void> _control(McpProfile profile, String method) async {
  final response = await profile.run('gdbus', [
    'call',
    '--session',
    '--dest',
    reminderAppId,
    '--object-path',
    reminderControlPath,
    '--method',
    '$reminderControlName.$method',
  ]);
  expect((response.stdout as String).trim(), '()');
}

Future<String?> _owner(McpProfile profile) async {
  final response = await Process.run(
    'gdbus',
    [
      'call',
      '--session',
      '--dest',
      'org.freedesktop.DBus',
      '--object-path',
      '/org/freedesktop/DBus',
      '--method',
      'org.freedesktop.DBus.GetNameOwner',
      reminderAppId,
    ],
    environment: profile.environment,
    includeParentEnvironment: false,
  ).timeout(const Duration(seconds: 5));
  if (response.exitCode != 0 &&
      (response.stderr as String).contains('NameHasNoOwner')) {
    return null;
  }
  expect(response.exitCode, 0, reason: response.stderr as String);
  return (response.stdout as String).trim();
}

Future<DesktopTestWindow?> _card(McpProfile profile) async =>
    (await profile.windows()).where((entry) => entry.width == 440).singleOrNull;

Future<void> _capture(
  McpProfile profile,
  Directory evidence,
  String name,
) async => profile.run('magick', [
  'import',
  '-window',
  'root',
  path.join(evidence.path, '$name.png'),
]);

Future<({String memory, int ticks})> _footprint(int pid) async {
  final status = await File('/proc/$pid/status').readAsLines();
  final mappings = await File('/proc/$pid/smaps_rollup').readAsLines();
  final process = await File('/proc/$pid/stat').readAsString();
  final fields = process.substring(process.lastIndexOf(')') + 2).split(' ');
  final ticks = int.parse(fields[11]) + int.parse(fields[12]);
  return (
    memory: [
      status.singleWhere((line) => line.startsWith('VmRSS:')).trim(),
      mappings.singleWhere((line) => line.startsWith('Pss:')).trim(),
    ].join(', '),
    ticks: ticks,
  );
}
