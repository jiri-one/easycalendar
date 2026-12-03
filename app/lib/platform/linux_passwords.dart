import 'dart:convert';

import 'package:dbus/dbus.dart';

import '../core/calendar.dart';
import 'calendar_control.dart';

class KeyringUnavailable implements Exception {
  const KeyringUnavailable();
}

class LinuxPasswords implements PasswordStore {
  const LinuxPasswords();

  @override
  Future<String?> read(String key) async {
    final bus = DBusClient.session();
    try {
      return await _read(bus, key).timeout(calendarControlTimeout);
    } catch (_) {
      throw const KeyringUnavailable();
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
      throw UnsupportedError('Keyring access is read-only');

  @override
  Future<void> delete(String key) =>
      throw UnsupportedError('Keyring access is read-only');
}
