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
    final alias = await remote.callMethod(service, 'ReadAlias', [
      DBusString('default'),
    ], replySignature: DBusSignature('o'));
    final collectionPath = alias.returnValues.single.asObjectPath();
    if (collectionPath.value == '/') return null;
    final collection = DBusRemoteObject(bus, name: owner, path: collectionPath);
    final matches = await collection.callMethod(
      'org.freedesktop.Secret.Collection',
      'SearchItems',
      [
        DBusDict(DBusSignature('s'), DBusSignature('s'), {
          DBusString('account'): DBusString('$calendarAppId.secureStorage'),
        }),
      ],
      replySignature: DBusSignature('ao'),
    );
    final items = matches.returnValues.single.asArray();
    if (items.isEmpty) return null;
    if (items.length != 1) throw StateError('Secret Service item is ambiguous');
    final item = DBusRemoteObject(
      bus,
      name: owner,
      path: items.single.asObjectPath(),
    );
    final locked = await item.getProperty(
      'org.freedesktop.Secret.Item',
      'Locked',
    );
    if (locked.asBoolean()) throw StateError('Secret Service item is locked');
    final session = await remote.callMethod(service, 'OpenSession', [
      DBusString('plain'),
      DBusVariant(DBusString('')),
    ], replySignature: DBusSignature('vo'));
    final sessionPath = session.returnValues.last.asObjectPath();
    try {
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
          .getNameOwner(calendarAppId)
          .timeout(calendarControlTimeout);
      if (owner == null) return 'closed';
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
          .getNameOwner(calendarAppId)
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
      final lock = await lockDesktopCache(directory, FileLock.exclusive);
      final bool changed;
      try {
        if (await bus
            .nameHasOwner(calendarAppId)
            .timeout(calendarControlTimeout)) {
          throw const ToolFailure(
            'desktop_unavailable',
            'EasyCalendar is starting. Retry the visibility change shortly.',
          );
        }
        final cache = await CalendarCache.openLocalSettings(
          path.join(directory, 'calendar.sqlite'),
        );
        try {
          changed = await cache.compareVisibility(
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
      if (changed) unawaited(notifySync());
      return changed;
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
  tz.Location? packaged = _zoneName(Platform.environment['TZ']);
  if (packaged == null) {
    try {
      packaged = _zoneName(await File('/etc/localtime').resolveSymbolicLinks());
    } on FileSystemException {
      packaged = null;
    }
  }
  if (packaged == null) {
    try {
      packaged = _zoneName(await File('/etc/timezone').readAsString());
    } on FileSystemException {
      packaged = null;
    }
  }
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

tz.Location? _zoneName(String? value) {
  final name = value?.trim().replaceFirst(RegExp(r'^:'), '');
  if (name == null || name.isEmpty) return null;
  final iana = name
      .split('/zoneinfo/')
      .last
      .replaceFirst(RegExp(r'^(posix|right)/'), '');
  return resolveCalendarZone(iana);
}
