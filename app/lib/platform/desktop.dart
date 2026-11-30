import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import 'linux_time_zone.dart';

const _channel = MethodChannel('easycalendar/desktop');

Future<String?> desktopFont() async {
  try {
    return await _channel.invokeMethod<String>('getDesktopFont');
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

Future<void> closeDesktopWindow() => _channel.invokeMethod<void>('closeWindow');

void setDesktopCloseHandler(Future<bool> Function()? prepare) {
  _channel.setMethodCallHandler((call) async {
    if (call.method != 'prepareClose') return null;
    return prepare == null || await prepare();
  });
}

Future<tz.Location?> systemZone() async {
  zones.initializeTimeZones();
  try {
    final packagedZone = resolveCalendarZone(
      (await _channel.invokeMethod<String>('getTimeZone')) ?? '',
    );
    if (packagedZone == null) return null;
    final zone = await extendLinuxZone(packagedZone);
    tz.timeZoneDatabase.locations[zone.name] = zone;
    return zone;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

Future<String> desktopCacheDirectory() async {
  final directory = await _channel.invokeMethod<String>('getCacheDirectory');
  if (directory == null) throw StateError('Application storage is unavailable');
  return directory;
}

class DesktopPasswords implements PasswordStore {
  const DesktopPasswords();
  static const _storage = FlutterSecureStorage();

  String _name(String key) => 'one.jiri.easycalendar.account.$key';

  @override
  Future<String?> read(String key) => _storage.read(key: _name(key));

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: _name(key), value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: _name(key));
}
