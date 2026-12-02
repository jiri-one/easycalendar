import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/mcp/event_input.dart' show parseDay;
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/platform/calendar_control.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show DatabaseException;

import 'fixtures.dart';
import 'mcp_support.dart';

void main() {
  final binary = Platform.environment['EASYCALENDAR_MCP_TEST_DESKTOP'];
  test(
    'the running Linux calendar sees MCP writes without F5',
    () async {
      final proxy = await DavTestProxy.start();
      final profile = await McpProfile.create(proxy.uri, seedAccount: false);
      final mcp = await McpProcess.start(profile);
      await mcp.initialize();
      final evidence = Directory(
        Platform.environment['EASYCALENDAR_MCP_TEST_EVIDENCE'] ??
            profile.directory.path,
      );
      await evidence.create(recursive: true);
      final xvfb = await profile.start('Xvfb', [
        '-displayfd',
        '1',
        '-screen',
        '0',
        '1280x900x24',
        '-nolisten',
        'tcp',
      ]);
      final screen = await xvfb.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 5));
      profile.environment['DISPLAY'] = ':$screen';
      final window = await profile.start(
        binary!,
        [],
        errorLog: File(path.join(evidence.path, 'desktop-launch.log')),
      );
      unawaited(window.stdout.drain<void>());
      await profile.waitFor(
        () => profile.hasOwner(calendarAppId),
        reason: 'The running desktop did not register its sync service',
      );
      await _requestSync(profile);
      await profile.stdinCommand(
        'python3',
        ['-I', '-c', _signIn],
        jsonEncode([
          proxy.uri.toString(),
          'easycalendar',
          'easycalendar-local',
        ]),
      );
      try {
        await profile.waitFor(
          () async {
            // The first sync after sign-in can hold the write lock for seconds.
            try {
              final cache = await CalendarCache.openReadOnly(profile.database);
              try {
                return await cache.account() != null;
              } finally {
                await cache.close();
              }
            } on DatabaseException {
              return false;
            }
          },
          timeout: const Duration(seconds: 30),
          reason: 'The desktop did not save its synthetic CalDAV account',
        );
      } catch (_) {
        await profile.run('magick', [
          'import',
          '-window',
          'root',
          path.join(evidence.path, 'desktop-sign-in-failed.png'),
        ]);
        rethrow;
      }

      final nonce = DateTime.now().microsecondsSinceEpoch % 10000;
      final created = await mcp.call('calendar_create', {
        'name': 'MCP Live Test',
      });
      expect(created['desktopSync'], 'requested');
      final calendar = Uri.parse(map(created['calendar'])['href']! as String);
      final remote = http.Client();
      addTearDown(remote.close);
      addTearDown(() async {
        final result = await remote.delete(
          testDav.resolve(calendar.path),
          headers: {'Authorization': basicAuthorization()},
        );
        expect(result.statusCode, 204);
      });

      Future<T> fromCache<T>(Future<T> Function(CalendarCache) action) async {
        final cache = await CalendarCache.openReadOnly(profile.database);
        try {
          return await action(cache);
        } finally {
          await cache.close();
        }
      }

      Future<void> calendarContains(
        bool Function(List<Uri>) check,
        String operation,
      ) async {
        final timer = Stopwatch()..start();
        await profile.waitFor(
          () async => check(
            await fromCache(
              (cache) async => (await cache.etags(calendar)).keys.toList(),
            ),
          ),
        );
        stdout.writeln(
          '$operation reached the running app in ${timer.elapsedMilliseconds} ms',
        );
      }

      await profile.waitFor(
        () => fromCache(
          (cache) async =>
              (await cache.calendars()).any((entry) => entry.href == calendar),
        ),
        reason: 'The desktop did not see the created calendar',
      );
      final today = dayOf(DateTime.now()).toIso8601String().substring(0, 10);
      Future<void> screenshot(String name) => profile.run('magick', [
        'import',
        '-window',
        'root',
        path.join(evidence.path, '$name.png'),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 220));
      await screenshot('desktop-before');

      final reportCaptured = Completer<void>();
      final allowReport = Completer<void>();
      proxy.afterForward = (request, response) async {
        if (request.method == 'REPORT' &&
            request.uri.path == calendar.path &&
            !reportCaptured.isCompleted) {
          reportCaptured.complete();
          await allowReport.future.timeout(const Duration(seconds: 10));
        }
      };
      addTearDown(() {
        if (!allowReport.isCompleted) allowReport.complete();
      });
      await _requestSync(profile);
      await reportCaptured.future.timeout(const Duration(seconds: 8));

      final event = await mcp.call('event_create', {
        'calendar': calendar.toString(),
        'title': 'MCP live $nonce',
        'start': today,
      });
      expect(event['desktopSync'], 'requested');
      final href = Uri.parse(changedHref(event));
      expect(
        await fromCache((cache) => cache.etags(calendar)),
        isNot(contains(href)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      allowReport.complete();
      await calendarContains((hrefs) => hrefs.contains(href), 'Queued create');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      await screenshot('desktop-after-create');

      final visibility = await mcp.call('calendar_set_visibility', {
        'calendar': calendar.toString(),
        'visible': false,
      });
      expect(visibility['desktopSync'], 'requested');
      expect(
        await fromCache(
          (cache) async => (await cache.calendars())
              .singleWhere((entry) => entry.href == calendar)
              .visible,
        ),
        false,
      );
      await undo(mcp, visibility);

      final rename = await mcp.call('calendar_update', {
        'calendar': calendar.toString(),
        'name': 'MCP Live Renamed',
      });
      expect(rename['desktopSync'], 'requested');
      await profile.waitFor(
        () => fromCache(
          (cache) async => (await cache.calendars()).any(
            (entry) =>
                entry.href == calendar && entry.name == 'MCP Live Renamed',
          ),
        ),
      );

      final input = await profile.createIcs('desktop.ics', '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:easycalendar-mcp-live-$nonce
DTSTAMP:20261001T120000Z
DTSTART;VALUE=DATE:${today.replaceAll('-', '')}
SUMMARY:MCP live import
END:VEVENT
END:VCALENDAR
''');
      final imported = await mcp.call('calendar_import', {
        'calendar': calendar.toString(),
        'path': input,
      });
      expect(imported['desktopSync'], 'requested');
      final importedHref = Uri.parse(changedHref(imported));
      await calendarContains((hrefs) => hrefs.contains(importedHref), 'Import');
      final restored = await undo(mcp, event);
      expect(restored['desktopSync'], 'requested');
      await calendarContains((hrefs) => !hrefs.contains(href), 'Undo');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      await screenshot('desktop-after-undo');

      final medication = await mcp.call('medication_plan_save', {
        'plan': {
          'calendar': calendar.toString(),
          'name': 'MCP live medication',
          'start': '${today}T08:00',
          'unitPreset': 'tablet',
          'packs': [
            {
              'units': 3,
              'unitsPerDose': 1,
              'times': ['08:00'],
            },
          ],
          'callReminder': {'enabled': false},
        },
      });
      expect(medication['desktopSync'], 'requested');
      final dose = Uri.parse((medication['hrefs'] as List).single as String);
      await calendarContains(
        (hrefs) => hrefs.contains(dose),
        'Medication plan',
      );
      final medicationResource = await fromCache(
        (cache) async => (await cache.snapshot()).resources.singleWhere(
          (resource) => resource.href == dose,
        ),
      );
      expect(
        medicationResource.raw,
        contains('SUMMARY:MCP live medication 1 tablet'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      await screenshot('desktop-medication-plan');
      final tomorrow = shiftDays(
        parseDay(today),
        1,
      ).toIso8601String().substring(0, 10);
      final doses = maps(
        (await mcp.call('event_list', {
          'calendar': calendar.toString(),
          'from': today,
          'until': tomorrow,
        }))['events'],
      );
      final doseEvent = doses.singleWhere(
        (event) => event['href'] == dose.toString(),
      );
      final marked = await mcp.call('medication_dose_taken', {
        'href': doseEvent['href'],
        'etag': doseEvent['etag'],
        'recurrenceId': doseEvent['recurrenceId'],
        'taken': true,
      });
      Future<bool> hasTakenDose() => fromCache(
        (cache) async => (await cache.snapshot()).resources.any(
          (resource) =>
              resource.href == dose &&
              resource.raw.contains(medicationTakenProperty),
        ),
      );
      expect(marked['desktopSync'], 'requested');
      await profile.waitFor(hasTakenDose);
      await screenshot('desktop-medication-taken');
      expect((await undo(mcp, marked))['desktopSync'], 'requested');
      await profile.waitFor(() async => !await hasTakenDose());
      await undo(mcp, medication);
      await calendarContains(
        (hrefs) => !hrefs.contains(dose),
        'Medication undo',
      );

      window.kill();
      await window.exitCode.timeout(const Duration(seconds: 8));
      await profile.waitFor(() async => !await profile.hasOwner(calendarAppId));
      final afterClose = await undo(mcp, imported);
      expect(afterClose['desktopSync'], 'closed');
      expect(await profile.hasOwner(calendarAppId), false);
    },
    skip: binary == null
        ? 'Set EASYCALENDAR_MCP_TEST_DESKTOP to the Linux release executable.'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _requestSync(McpProfile profile) async {
  final request = await profile.run('gdbus', [
    'call',
    '--session',
    '--dest',
    calendarAppId,
    '--object-path',
    '/one/jiri/easycalendar/Control',
    '--method',
    '$calendarControlName.Sync',
  ]);
  expect((request.stdout as String).trim(), '()');
}

const _signIn = '''
import ctypes as c
import json
import sys
import time

x11 = c.CDLL("libX11.so.6")
xtest = c.CDLL("libXtst.so.6")
display_type = c.c_void_p
window_type = c.c_ulong
x11.XOpenDisplay.argtypes = [c.c_char_p]
x11.XOpenDisplay.restype = display_type
x11.XDefaultRootWindow.argtypes = [display_type]
x11.XDefaultRootWindow.restype = window_type
x11.XQueryTree.argtypes = [
    display_type, window_type, c.POINTER(window_type), c.POINTER(window_type),
    c.POINTER(c.POINTER(window_type)), c.POINTER(c.c_uint),
]
class Attributes(c.Structure):
    _fields_ = [
        ("x", c.c_int), ("y", c.c_int), ("width", c.c_int), ("height", c.c_int),
        ("border_width", c.c_int), ("depth", c.c_int), ("visual", c.c_void_p),
        ("root", window_type), ("class", c.c_int), ("bit_gravity", c.c_int),
        ("win_gravity", c.c_int), ("backing_store", c.c_int),
        ("backing_planes", c.c_ulong), ("backing_pixel", c.c_ulong),
        ("save_under", c.c_int), ("colormap", c.c_ulong),
        ("map_installed", c.c_int), ("map_state", c.c_int),
        ("all_event_masks", c.c_long), ("your_event_mask", c.c_long),
        ("do_not_propagate_mask", c.c_long), ("override_redirect", c.c_int),
        ("screen", c.c_void_p),
    ]

x11.XGetWindowAttributes.argtypes = [display_type, window_type, c.POINTER(Attributes)]
x11.XFree.argtypes = [c.c_void_p]
x11.XFetchName.argtypes = [display_type, window_type, c.POINTER(c.c_char_p)]
x11.XSetInputFocus.argtypes = [display_type, window_type, c.c_int, c.c_ulong]
x11.XStringToKeysym.argtypes = [c.c_char_p]
x11.XStringToKeysym.restype = c.c_ulong
x11.XKeysymToKeycode.argtypes = [display_type, c.c_ulong]
x11.XKeysymToKeycode.restype = c.c_ubyte
x11.XFlush.argtypes = [display_type]
xtest.XTestFakeKeyEvent.argtypes = [display_type, c.c_uint, c.c_int, c.c_ulong]

display = x11.XOpenDisplay(None)
assert display
root = x11.XDefaultRootWindow(display)
def find_window():
    root_return, parent = window_type(), window_type()
    children, length = c.POINTER(window_type)(), c.c_uint()
    assert x11.XQueryTree(display, root, c.byref(root_return), c.byref(parent),
                          c.byref(children), c.byref(length))
    try:
        for window in children[:length.value]:
            attributes = Attributes()
            if not x11.XGetWindowAttributes(display, window, c.byref(attributes)):
                continue
            if attributes.map_state != 2:
                continue
            title = c.c_char_p()
            if x11.XFetchName(display, window, c.byref(title)):
                try:
                    if title.value == b"EasyCalendar":
                        return window
                finally:
                    x11.XFree(title)
        return None
    finally:
        if children:
            x11.XFree(children)

deadline = time.monotonic() + 8
while not (window := find_window()):
    if time.monotonic() > deadline:
        raise SystemExit("EasyCalendar window is not visible on the test display")
    time.sleep(0.06)
x11.XSetInputFocus(display, window, 2, 0)
x11.XFlush(display)
time.sleep(0.25)

def send(name, pressed):
    code = x11.XKeysymToKeycode(display, x11.XStringToKeysym(name.encode()))
    assert code
    xtest.XTestFakeKeyEvent(display, code, pressed, 0)

def key(name, shifted=False):
    if shifted:
        send("Shift_L", 1)
    send(name, 1)
    send(name, 0)
    if shifted:
        send("Shift_L", 0)
    x11.XFlush(display)
    time.sleep(0.012)

for index, value in enumerate(json.load(sys.stdin)):
    if index:
        key("Tab")
        time.sleep(0.18)
    for character in value:
        lookup = {":": ("semicolon", True), "/": ("slash", False),
                  ".": ("period", False), "-": ("minus", False)}
        key(*lookup.get(character, (character, False)))
    time.sleep(0.22)
key("Return")
''';
