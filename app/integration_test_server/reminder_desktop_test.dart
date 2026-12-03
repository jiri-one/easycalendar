import 'dart:async';
import 'dart:convert';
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
    'reminders run independently, preserve snoozes, and record a dose',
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
      final xvfb = await profile.start('Xvfb', [
        '-displayfd',
        '1',
        '-screen',
        '0',
        '1280x900x24',
        '-nolisten',
        'tcp',
      ]);
      final display = await utf8.decoder
          .bind(xvfb.stdout)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 5));
      profile.environment['DISPLAY'] = ':$display';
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
      expect(await _screen(profile), isEmpty);
      expect(await soundLog.exists(), isFalse);
      final desktop = await profile.start(
        binary,
        [],
        errorLog: File(path.join(evidence.path, 'calendar.log')),
      );
      unawaited(desktop.stdout.drain<void>());
      await signInDesktop(profile);
      await profile.waitFor(
        () async =>
            (await _screen(profile)).isNotEmpty &&
            _rows(
              reminderDatabase,
              'SELECT href FROM calendar WHERE href = ?',
              [calendar.toString()],
            ).isNotEmpty,
        timeout: const Duration(seconds: 15),
        reason: 'The service did not sync after desktop account setup',
      );
      final window = (await _screen(profile)).single;
      await _keys(profile, ['focus', '${window.id}', 'Control_L+n']);
      await _keys(profile, [...'windowwrite'.split(''), 'Return']);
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
        (await _screen(profile)).where((entry) => entry.width == 440),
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
        (await _screen(profile))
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
      await _keys(profile, ['1']);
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
      await _keys(profile, ['Escape']);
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
              (await soundLog.readAsLines()).length == 2,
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
      await _keys(profile, ['Return']);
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
      await _keys(profile, ['Control_L+z']);
      await profile.waitFor(
        () async => !taken(
          (await dav.getResourceForWrite(otherCalendar, doseHref))!.raw,
        ),
        reason: 'Undo did not reverse the dose record',
      );
      await _keys(profile, ['focus', '${window.id}', 'Control_L+q']);
      expect(await desktop.exitCode.timeout(const Duration(seconds: 5)), 0);
      expect(await profile.hasOwner(reminderAppId), isTrue);
      expect(await _card(profile), isNotNull);

      final settings = await CalendarCache.open(profile.database);
      await settings.setPreferences({'remindersEnabled': 'false'});
      await settings.close();
      await _control(profile, 'Quit');
      expect(await service.exitCode.timeout(const Duration(seconds: 5)), 0);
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

Future<({int id, int x, int y, int width, int height, bool focused})?> _card(
  McpProfile profile,
) async =>
    (await _screen(profile)).where((entry) => entry.width == 440).singleOrNull;

Future<List<({int id, int x, int y, int width, int height, bool focused})>>
_screen(McpProfile profile) async {
  final result = await profile.run('python3', ['-I', '-c', _x11]);
  return [
    for (final [int id, int x, int y, int width, int height, bool focused]
        in jsonDecode(result.stdout as String) as List)
      (id: id, x: x, y: y, width: width, height: height, focused: focused),
  ];
}

Future<void> _keys(McpProfile profile, List<String> keys) async =>
    profile.run('python3', ['-I', '-c', _x11, ...keys]);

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

const _x11 = '''
import ctypes as c
import json
import sys
import time

x11 = c.CDLL("libX11.so.6")
xtest = c.CDLL("libXtst.so.6")
pt, window = c.c_void_p, c.c_ulong
def api(module, name, result, *args):
    func = getattr(module, name)
    func.restype = result
    func.argtypes = args
    return func

display = api(x11, "XOpenDisplay", pt, c.c_char_p)(None)
assert display
root = api(x11, "XDefaultRootWindow", window, pt)(display)
flush = api(x11, "XFlush", c.c_int, pt)
args = sys.argv[1:]
if args[:1] == ["focus"]:
    api(x11, "XSetInputFocus", c.c_int, pt, window, c.c_int, c.c_ulong)(
        display, int(args[1]), 2, 0)
    flush(display)
    time.sleep(0.25)
    args = args[2:]
if args:
    symbol = api(x11, "XStringToKeysym", c.c_ulong, c.c_char_p)
    keycode = api(x11, "XKeysymToKeycode", c.c_uint, pt, c.c_ulong)
    key = api(xtest, "XTestFakeKeyEvent", c.c_int, pt, c.c_uint, c.c_int, c.c_ulong)
    for chord in args:
        codes = [keycode(display, symbol(name.encode())) for name in chord.split("+")]
        assert all(codes), chord
        for code in codes:
            key(display, code, 1, 0)
        for code in reversed(codes):
            key(display, code, 0, 0)
        flush(display)
        time.sleep(0.025)
    time.sleep(0.3)
    sys.exit(0)

class Attributes(c.Structure):
    _fields_ = [
        (name, c.c_int) for name in ("x", "y", "width", "height", "border", "depth")
    ] + [("visual", pt), ("root", window)] + [
        (name, c.c_int) for name in ("window_class", "bit_gravity", "win_gravity", "backing_store")
    ] + [("backing_planes", c.c_ulong), ("backing_pixel", c.c_ulong),
         ("save_under", c.c_int), ("colormap", c.c_ulong), ("map_installed", c.c_int),
         ("map_state", c.c_int), ("all_event_masks", c.c_long),
         ("your_event_mask", c.c_long), ("do_not_propagate_mask", c.c_long),
         ("override_redirect", c.c_int), ("screen", pt)]

query = api(x11, "XQueryTree", c.c_int, pt, window, c.POINTER(window),
            c.POINTER(window), c.POINTER(c.POINTER(window)), c.POINTER(c.c_uint))
attributes = api(x11, "XGetWindowAttributes", c.c_int, pt, window, c.POINTER(Attributes))
focused = window()
api(x11, "XGetInputFocus", c.c_int, pt, c.POINTER(window), c.POINTER(c.c_int))(
    display, c.byref(focused), c.byref(c.c_int()))
children, length = c.POINTER(window)(), c.c_uint()
assert query(display, root, c.byref(window()), c.byref(window()),
             c.byref(children), c.byref(length))
result = []
for child in children[:length.value]:
    geometry = Attributes()
    if (attributes(display, child, c.byref(geometry)) and geometry.map_state == 2
            and geometry.width >= 440):
        result.append([child, geometry.x, geometry.y, geometry.width, geometry.height,
                       focused.value == child])
print(json.dumps(result))
''';
