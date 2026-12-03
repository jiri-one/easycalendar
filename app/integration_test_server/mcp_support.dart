import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/platform/calendar_control.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;

import 'fixtures.dart';

const testSecretKey = 'mcp-test-profile';
final testDav = Uri.parse(
  Platform.environment['EASYCALENDAR_CADDY'] == 'true'
      ? 'http://127.0.0.1:18143'
      : endpoint.toString(),
);

class McpProfile {
  McpProfile(this.directory, this.environment, this.uri);

  final Directory directory;
  final Map<String, String> environment;
  final Uri uri;

  String get data => environment['XDG_DATA_HOME']!;
  String get appDirectory => path.join(data, calendarAppId);
  String get database => path.join(appDirectory, 'calendar.sqlite');

  static Future<McpProfile> create(Uri uri, {bool seedAccount = true}) async {
    final directory = await Directory.systemTemp.createTemp(
      'easycalendar-mcp-test-',
    );
    addTearDown(() async {
      final deadline = Stopwatch()..start();
      while (true) {
        try {
          await directory.delete(recursive: true);
          return;
        } on FileSystemException catch (error) {
          // Private FUSE mounts can still be disconnecting after D-Bus exits.
          if (error.osError?.errorCode != 107 ||
              deadline.elapsed >= const Duration(seconds: 3)) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    });
    final environment = {
      'PATH': Platform.environment['PATH']!,
      'TMPDIR': directory.path,
      'HOME': directory.path,
      'XDG_CACHE_HOME': path.join(directory.path, 'cache'),
      'XDG_CONFIG_HOME': path.join(directory.path, 'config'),
      'XDG_DATA_HOME': path.join(directory.path, 'data'),
      'XDG_RUNTIME_DIR': path.join(directory.path, 'runtime'),
      'TZ': 'Europe/Prague',
      'LANG': 'en_US.UTF-8',
      'GDK_BACKEND': 'x11',
      'GTK_USE_PORTAL': '0',
      'NO_AT_BRIDGE': '1',
    };
    final profile = McpProfile(directory, environment, uri);
    for (final (name, value) in environment.entries.map(
      (entry) => (entry.key, entry.value),
    )) {
      if (name.startsWith('XDG_')) await Directory(value).create();
    }
    await profile.run('chmod', ['700', environment['XDG_RUNTIME_DIR']!]);
    final bus = await profile.start('dbus-daemon', [
      '--session',
      '--nofork',
      '--print-address=1',
    ]);
    final address = await utf8.decoder
        .bind(bus.stdout)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 5));
    environment['DBUS_SESSION_BUS_ADDRESS'] = address;

    final keyring = await profile.start('gnome-keyring-daemon', [
      '--foreground',
      '--components=secrets',
    ]);
    unawaited(keyring.stdout.drain<void>());
    await profile.waitFor(() => profile.hasOwner('org.freedesktop.secrets'));
    await profile.stdinCommand(
      'python3',
      [
        '-I',
        '-c',
        '''
import sys
import gi
gi.require_version("Secret", "1")
from gi.repository import Secret

name = "$calendarAppId/FlutterSecureStorage"
schema = Secret.Schema.new(name, Secret.SchemaFlags.NONE,
                           {"account": Secret.SchemaAttributeType.STRING})
service = Secret.Service.get_sync(Secret.ServiceFlags.OPEN_SESSION)
session = Secret.Collection.for_alias_sync(
    service, Secret.COLLECTION_SESSION, Secret.CollectionFlags.NONE)
assert service.set_alias_sync(Secret.COLLECTION_DEFAULT, session)
credentials = sys.stdin.read()
if credentials:
    assert Secret.password_store_sync(
        schema, {"account": "$calendarAppId.secureStorage"},
        Secret.COLLECTION_SESSION, "Synthetic calendar credential", credentials
    )
''',
      ],
      seedAccount
          ? jsonEncode({
              '$calendarAppId.account.$testSecretKey': 'easycalendar-local',
            })
          : '',
    );

    if (!seedAccount) return profile;
    await Directory(profile.appDirectory).create();
    await profile.run('chmod', ['700', profile.appDirectory]);
    final client = http.Client();
    final cache = await CalendarCache.open(profile.database);
    try {
      final caldav = connect(client, url: uri);
      await cache.setAccount(
        Account(secretKey: testSecretKey, url: uri, username: 'easycalendar'),
        await caldav.discover(),
        replace: false,
      );
      await cache.setPreferences({
        'timedReminders': '[900]',
        'allDayReminders': '[-32400]',
        'replyDelivery': 'thunderbird',
      });
    } finally {
      client.close();
      await cache.close();
    }
    return profile;
  }

  Future<bool> hasOwner(String name) async {
    final result = await run('gdbus', [
      'call',
      '--session',
      '--dest',
      'org.freedesktop.DBus',
      '--object-path',
      '/org/freedesktop/DBus',
      '--method',
      'org.freedesktop.DBus.NameHasOwner',
      name,
    ]);
    return (result.stdout as String).trim() == '(true,)';
  }

  Future<Process> start(
    String program,
    List<String> args, {
    File? errorLog,
  }) async {
    final process = await Process.start(
      program,
      args,
      environment: environment,
      includeParentEnvironment: false,
    );
    if (errorLog == null) {
      unawaited(process.stderr.drain<void>());
    } else {
      unawaited(process.stderr.pipe(errorLog.openWrite()));
    }
    addTearDown(() async {
      process.kill();
      await process.exitCode.timeout(const Duration(seconds: 5));
    });
    return process;
  }

  Future<ProcessResult> run(String program, List<String> args) async {
    final result = await Process.run(
      program,
      args,
      environment: environment,
      includeParentEnvironment: false,
    ).timeout(const Duration(seconds: 10));
    expect(result.exitCode, 0, reason: '$program failed');
    return result;
  }

  Future<void> stdinCommand(
    String program,
    List<String> args,
    String input,
  ) async {
    final process = await Process.start(
      program,
      args,
      environment: environment,
      includeParentEnvironment: false,
    );
    addTearDown(process.kill);
    final errors = utf8.decoder.bind(process.stderr).join();
    unawaited(process.stdout.drain<void>());
    process.stdin.write(input);
    await process.stdin.close();
    expect(
      await process.exitCode.timeout(const Duration(seconds: 10)),
      0,
      reason: '$program failed: ${await errors}',
    );
  }

  Future<void> waitFor(
    Future<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 5),
    String? reason,
  }) async {
    final timer = Stopwatch()..start();
    do {
      if (await condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 60));
    } while (timer.elapsed < timeout);
    fail('${reason ?? 'Condition did not become true'} after ${timer.elapsed}');
  }

  Future<String> createIcs(String filename, String text) async {
    final file = File(path.join(directory.path, filename));
    await file.writeAsBytes(encodeIcalendar(text));
    return file.path;
  }
}

Future<void> signInDesktop(McpProfile profile) => profile.stdinCommand(
  'python3',
  ['-I', '-c', _signIn],
  jsonEncode([profile.uri.toString(), 'easycalendar', 'easycalendar-local']),
);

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

class McpProcess {
  McpProcess(this.process)
    : _output = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );

  final Process process;
  final StreamIterator<String> _output;
  int _id = 0;

  static Future<McpProcess> start(McpProfile profile) async {
    final executable = Platform.environment['EASYCALENDAR_MCP_TEST_BIN'];
    final child = await profile.start(
      executable ?? 'dart',
      executable == null ? ['run', 'bin/easycalendar_mcp.dart'] : [],
    );
    final mcp = McpProcess(child);
    addTearDown(mcp.close);
    return mcp;
  }

  Future<void> initialize() async {
    final reply = await request('initialize', {
      'protocolVersion': '2025-11-25',
      'capabilities': <String, Object?>{},
      'clientInfo': {'name': 'easycalendar-integration', 'version': '1'},
    });
    expect(reply['protocolVersion'], '2025-11-25');
    expect(map(reply['capabilities']), contains('tools'));
    process.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
    expect(await request('ping'), isEmpty);
  }

  Future<Map<String, Object?>> request(
    String method, [
    Map<String, Object?>? params,
  ]) async {
    final id = ++_id;
    process.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': ?params,
      }),
    );
    await process.stdin.flush();
    expect(
      await _output.moveNext().timeout(const Duration(seconds: 35)),
      isTrue,
    );
    final reply = map(jsonDecode(_output.current));
    expect(reply['id'], id);
    expect(reply['error'], isNull);
    return map(reply['result']);
  }

  Future<Map<String, Object?>> call(
    String name, [
    Map<String, Object?> arguments = const {},
    String? expectedError,
  ]) async {
    final result = await request('tools/call', {
      'name': name,
      'arguments': arguments,
    });
    expect(
      result['isError'] == true,
      expectedError != null,
      reason: '$name returned $result',
    );
    final content = map(result['structuredContent']);
    expect(content['code'], expectedError);
    return content;
  }

  Future<void> close() async {
    await process.stdin.close();
    await _output.cancel();
    expect(await process.exitCode.timeout(const Duration(seconds: 8)), 0);
  }
}

Map<String, Object?> map(Object? value) =>
    (value as Map).cast<String, Object?>();

List<Map<String, Object?>> maps(Object? value) =>
    (value as List).map(map).toList();

class DavTestProxy {
  DavTestProxy(this.server, this.client);

  final HttpServer server;
  final http.Client client;
  FutureOr<void> Function(HttpRequest)? beforeForward;
  FutureOr<void> Function(HttpRequest, http.Response)? afterForward;
  int? Function(HttpRequest)? reject;
  int? Function(HttpRequest, http.Response)? responseStatus;
  Uri get uri => Uri.parse('http://127.0.0.1:${server.port}');

  static Future<DavTestProxy> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 18149);
    final client = http.Client();
    final proxy = DavTestProxy(server, client);
    server.listen(proxy._route);
    addTearDown(() async {
      await server.close(force: true);
      client.close();
    });
    return proxy;
  }

  Future<void> _route(HttpRequest incoming) async {
    try {
      await beforeForward?.call(incoming);
      if (reject?.call(incoming) case final status?) {
        await incoming.drain<void>();
        incoming.response.statusCode = status;
        return;
      }
      final outgoing = http.Request(
        incoming.method,
        testDav.resolveUri(incoming.uri),
      )..followRedirects = false;
      incoming.headers.forEach((name, values) {
        if (!const [
          'host',
          'content-length',
          'transfer-encoding',
          'connection',
          'accept-encoding',
        ].contains(name)) {
          outgoing.headers[name] = values.join(', ');
        }
      });
      outgoing.headers['Accept-Encoding'] = 'identity';
      outgoing.bodyBytes = await incoming.fold<List<int>>(
        [],
        (bytes, next) => bytes..addAll(next),
      );
      final response = await http.Response.fromStream(
        await client.send(outgoing),
      );
      await afterForward?.call(incoming, response);
      incoming.response.statusCode =
          responseStatus?.call(incoming, response) ?? response.statusCode;
      for (final entry in response.headers.entries) {
        if (!const [
          'transfer-encoding',
          'content-length',
          'connection',
        ].contains(entry.key)) {
          incoming.response.headers.set(entry.key, entry.value);
        }
      }
      incoming.response.add(response.bodyBytes);
    } catch (_) {
      incoming.response.statusCode = 502;
    } finally {
      await incoming.response.close();
    }
  }
}

String changedHref(Map<String, Object?> result) =>
    maps(result['changes']).first['href']! as String;

Future<Map<String, Object?>> undo(
  McpProcess mcp,
  Map<String, Object?> change,
) => mcp.call('change_undo', {'changeId': change['changeId']});
