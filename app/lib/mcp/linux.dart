import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:path/path.dart' as path;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../data/cache.dart';
import '../platform/calendar_control.dart';
import '../platform/linux_time_zone.dart';
import 'errors.dart';

class LinuxPasswords implements PasswordStore {
  const LinuxPasswords();

  @override
  Future<String?> read(String key) async {
    final bus = DBusClient.session();
    try {
      return await _read(bus, key).timeout(calendarControlTimeout);
    } catch (_) {
      throw const ToolFailure(
        'keyring',
        'The EasyCalendar keyring item could not be read. Check the user session and unlock the keyring.',
      );
    } finally {
      await bus.close();
    }
  }

  Future<String?> _read(DBusClient bus, String key) async {
    const service = 'org.freedesktop.Secret.Service';
    final owner = await bus.getNameOwner('org.freedesktop.secrets');
    if (owner == null) throw StateError('Secret Service is unavailable');
    final remote = DBusRemoteObject(
      bus,
      name: owner,
      path: DBusObjectPath('/org/freedesktop/secrets'),
    );
    final matches = await remote.callMethod(service, 'SearchItems', [
      DBusDict(DBusSignature('s'), DBusSignature('s'), {
        DBusString('account'): DBusString('$calendarAppId.secureStorage'),
      }),
    ], replySignature: DBusSignature('aoao'));
    final items = <(DBusRemoteObject, bool)>[];
    for (final (index, group) in matches.returnValues.indexed) {
      for (final candidate in group.asArray()) {
        final item = DBusRemoteObject(
          bus,
          name: owner,
          path: candidate.asObjectPath(),
        );
        final label = await item.getProperty(
          'org.freedesktop.Secret.Item',
          'Label',
        );
        if (label.asString() == '$calendarAppId/FlutterSecureStorage') {
          items.add((item, index == 1));
        }
      }
    }
    if (items.isEmpty) return null;
    if (items.length != 1 || items.single.$2) {
      throw StateError('Secret Service item is locked or ambiguous');
    }
    final session = await remote.callMethod(service, 'OpenSession', [
      DBusString('plain'),
      DBusVariant(DBusString('')),
    ], replySignature: DBusSignature('vo'));
    final sessionPath = session.returnValues.last.asObjectPath();
    try {
      final item = items.single.$1;
      final secret = await item.callMethod(
        'org.freedesktop.Secret.Item',
        'GetSecret',
        [sessionPath],
        replySignature: DBusSignature('(oayays)'),
      );
      final fields = secret.returnValues.single.asStruct();
      final json = jsonDecode(utf8.decode(fields[2].asByteArray().toList()));
      if (json is! Map<String, dynamic>) throw const FormatException();
      return json['$calendarAppId.account.$key'] as String?;
    } finally {
      await DBusRemoteObject(
        bus,
        name: owner,
        path: sessionPath,
      ).callMethod('org.freedesktop.Secret.Session', 'Close', []);
    }
  }

  @override
  Future<void> write(String key, String value) =>
      throw UnsupportedError('MCP keyring access is read-only');

  @override
  Future<void> delete(String key) =>
      throw UnsupportedError('MCP keyring access is read-only');
}

class LinuxCalendarControl {
  const LinuxCalendarControl(this.directory);

  final String directory;

  Future<String> notifySync() async {
    final bus = DBusClient.session();
    try {
      final owner = await bus
          .getNameOwner(calendarControlName)
          .timeout(calendarControlTimeout);
      if (owner == null) {
        return await bus
                .nameHasOwner(calendarAppId)
                .timeout(calendarControlTimeout)
            ? 'unavailable'
            : 'closed';
      }
      await calendarControlRemote(bus, owner)
          .callMethod(calendarControlName, 'Sync', [], noAutoStart: true)
          .timeout(calendarControlTimeout);
      return 'requested';
    } catch (_) {
      return 'unavailable';
    } finally {
      await bus.close();
    }
  }

  Future<bool> compareVisibility(
    Account account,
    Uri href,
    bool expected,
    bool visible,
  ) async {
    final bus = DBusClient.session();
    try {
      final owner = await bus
          .getNameOwner(calendarControlName)
          .timeout(calendarControlTimeout);
      if (owner != null) {
        final response = await calendarControlRemote(bus, owner)
            .callMethod(
              calendarControlName,
              'CompareVisibility',
              [
                DBusString(account.secretKey),
                DBusString(href.toString()),
                DBusBoolean(expected),
                DBusBoolean(visible),
              ],
              replySignature: DBusSignature('b'),
              noAutoStart: true,
            )
            .timeout(calendarControlTimeout);
        return response.returnValues.single.asBoolean();
      }
      if (await bus
          .nameHasOwner(calendarAppId)
          .timeout(calendarControlTimeout)) {
        throw const ToolFailure(
          'desktop_unavailable',
          'The running EasyCalendar does not accept visibility changes yet.',
        );
      }
      final lock = await lockDesktopCache(directory, FileLock.exclusive);
      try {
        final cache = await CalendarCache.open(
          path.join(directory, 'calendar.sqlite'),
        );
        try {
          return await cache.compareVisibility(
            account.secretKey,
            href,
            expected,
            visible,
          );
        } finally {
          await cache.close();
        }
      } finally {
        await lock.close();
      }
    } on ToolFailure {
      rethrow;
    } catch (_) {
      throw const ToolFailure(
        'desktop_unavailable',
        'Could not change visibility through EasyCalendar or lock its database.',
      );
    } finally {
      await bus.close();
    }
  }
}

Future<tz.Location> linuxCalendarZone() async {
  zones.initializeTimeZones();
  var name = Platform.environment['TZ'];
  if (name == null || name.isEmpty) {
    try {
      final local = await File('/etc/localtime').resolveSymbolicLinks();
      name = local.split('/zoneinfo/').last;
    } on FileSystemException {
      name = null;
    }
  }
  final packaged = resolveCalendarZone(name ?? '');
  if (packaged == null) {
    if (DateTime.now().timeZoneOffset == Duration.zero) return tz.UTC;
    throw const ToolFailure(
      'timezone',
      'Set TZ to a supported IANA time zone before running EasyCalendar MCP.',
    );
  }
  final zone = await extendLinuxZone(packaged);
  tz.timeZoneDatabase.locations[zone.name] = zone;
  return zone;
}
