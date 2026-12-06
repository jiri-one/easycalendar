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
typedef DesktopTestWindow = ({
  int id,
  int x,
  int y,
  int width,
  int height,
  bool focused,
});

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
          ? jsonEncode({'$calendarAppId.account.$testSecretKey': testPassword})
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
        Account(secretKey: testSecretKey, url: uri, username: testUser),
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

  Future<void> startDisplay() async {
    final xvfb = await start('Xvfb', [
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
    environment['DISPLAY'] = ':$display';
  }

  Future<void> signInDesktop() => stdinCommand('python3', [
    '-I',
    '-c',
    _desktopInput,
    'sign-in',
  ], jsonEncode([uri.toString(), testUser, testPassword]));

  Future<List<DesktopTestWindow>> windows() async {
    final result = await run('python3', ['-I', '-c', _desktopInput, 'windows']);
    return [
      for (final [int id, int x, int y, int width, int height, bool focused]
          in jsonDecode(result.stdout as String) as List)
        (id: id, x: x, y: y, width: width, height: height, focused: focused),
    ];
  }

  Future<void> sendKeys(List<String> chords, {int? focus}) async => run(
    'python3',
    ['-I', '-c', _desktopInput, 'keys', focus?.toString() ?? '', ...chords],
  );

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

const _desktopInput = '''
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


display = api(x11, "XOpenDisplay", pt, c.c_char_p)(None)
assert display
root = api(x11, "XDefaultRootWindow", window, pt)(display)
flush = api(x11, "XFlush", c.c_int, pt)
free = api(x11, "XFree", c.c_int, pt)


def calendar_windows():
    query = api(x11, "XQueryTree", c.c_int, pt, window, c.POINTER(window),
                c.POINTER(window), c.POINTER(c.POINTER(window)), c.POINTER(c.c_uint))
    attributes = api(x11, "XGetWindowAttributes", c.c_int, pt, window, c.POINTER(Attributes))
    fetch_name = api(x11, "XFetchName", c.c_int, pt, window, c.POINTER(c.c_char_p))
    children, length = c.POINTER(window)(), c.c_uint()
    assert query(display, root, c.byref(window()), c.byref(window()),
                 c.byref(children), c.byref(length))
    try:
        for child in children[:length.value]:
            geometry = Attributes()
            if not attributes(display, child, c.byref(geometry)) or geometry.map_state != 2:
                continue
            title = c.c_char_p()
            if fetch_name(display, child, c.byref(title)):
                try:
                    if title.value == b"EasyCalendar":
                        yield child, geometry
                finally:
                    free(title)
    finally:
        if children:
            free(children)


def focus(child):
    api(x11, "XSetInputFocus", c.c_int, pt, window, c.c_int, c.c_ulong)(display, child, 2, 0)
    flush(display)
    time.sleep(0.25)


symbol = api(x11, "XStringToKeysym", c.c_ulong, c.c_char_p)
keycode = api(x11, "XKeysymToKeycode", c.c_ubyte, pt, c.c_ulong)
key = api(xtest, "XTestFakeKeyEvent", c.c_int, pt, c.c_uint, c.c_int, c.c_ulong)


def press(chord, delay=0.025):
    codes = [keycode(display, symbol(name.encode())) for name in chord.split("+")]
    assert all(codes), chord
    for code in codes:
        key(display, code, 1, 0)
    for code in reversed(codes):
        key(display, code, 0, 0)
    flush(display)
    time.sleep(delay)


mode, *args = sys.argv[1:]
if mode == "windows":
    focused = window()
    api(x11, "XGetInputFocus", c.c_int, pt, c.POINTER(window), c.POINTER(c.c_int))(
        display, c.byref(focused), c.byref(c.c_int()))
    print(json.dumps([
        [child, geometry.x, geometry.y, geometry.width, geometry.height, focused.value == child]
        for child, geometry in calendar_windows()
    ]))
elif mode == "keys":
    if args[0]:
        focus(int(args[0]))
    for chord in args[1:]:
        press(chord)
    time.sleep(0.3)
else:
    assert mode == "sign-in"
    deadline = time.monotonic() + 8
    while not (child := next((child for child, area in calendar_windows() if area.width >= 640), None)):
        if time.monotonic() > deadline:
            raise SystemExit("EasyCalendar window is not visible on the test display")
        time.sleep(0.06)
    focus(child)
    lookup = {"@": "Shift_L+2", ":": "Shift_L+semicolon", "/": "slash", ".": "period", "-": "minus"}
    for index, value in enumerate(json.load(sys.stdin)):
        if index:
            press("Tab")
            time.sleep(0.18)
        for character in value:
            press(lookup.get(character, character), delay=0.012)
        time.sleep(0.22)
    press("Return")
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
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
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
