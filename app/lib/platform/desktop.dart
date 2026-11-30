import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as path;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../core/calendar_preferences.dart';
import 'linux_time_zone.dart';

const _channel = MethodChannel('easycalendar/desktop');

class DesktopAppearance {
  const DesktopAppearance({
    this.family = 'Sans',
    this.points = 10.5,
    this.textScale = 1,
    this.messages,
    this.timeLocale,
    this.firstWeekday,
    this.minimumDays,
    this.families = const [],
  });

  final String family;
  final double points;
  final double textScale;
  final String? messages;
  final String? timeLocale;
  final int? firstWeekday;
  final int? minimumDays;
  final List<String> families;

  static Future<DesktopAppearance> read() async {
    try {
      final data = await _channel.invokeMapMethod<String, Object?>(
        'getAppearance',
      );
      if (data == null) return const DesktopAppearance();
      final family = (data['family'] as String?)?.split(',').first.trim();
      final size = (data['points'] as num?)?.toDouble();
      final scale = (data['scale'] as num?)?.toDouble();
      return DesktopAppearance(
        family: family == null || family.isEmpty ? 'Sans' : family,
        points: size != null && size.isFinite && size > 0 ? size : 10.5,
        textScale: scale != null && scale.isFinite && scale > 0 ? scale : 1,
        messages: data['messages'] as String?,
        timeLocale: data['timeLocale'] as String?,
        firstWeekday: posixWeekday(
          data['weekOrigin'] as int? ?? 0,
          data['firstWeekday'] as int? ?? 0,
        ),
        minimumDays: data['minimumDays'] as int?,
        families: ((data['families'] as List?) ?? [])
            .whereType<String>()
            .toList(),
      );
    } on MissingPluginException {
      return const DesktopAppearance();
    } on PlatformException {
      return const DesktopAppearance();
    }
  }
}

Future<void> closeDesktopWindow() => _channel.invokeMethod<void>('closeWindow');

Future<String?> chooseCalendarFile({String? exportName}) =>
    _channel.invokeMethod<String>(
      exportName == null ? 'openCalendarFile' : 'saveCalendarFile',
      exportName,
    );

Future<void> writeCalendarFile(String target, List<int> bytes) async {
  final staging = await Directory(path.dirname(target))
      .createTemp('.easycalendar-');
  try {
    final file = File(path.join(staging.path, 'export.ics'));
    await file.writeAsBytes(bytes, flush: true);
    await file.rename(target);
  } finally {
    await staging.delete(recursive: true);
  }
}

Future<List<String>> takeCalendarFiles() async {
  return (await _channel.invokeListMethod<String>('takeCalendarFiles')) ?? [];
}

void setDesktopHandlers({
  Future<bool> Function()? prepare,
  void Function(String)? drop,
  void Function()? open,
}) {
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'prepareClose') {
      return prepare == null || await prepare();
    }
    if (call.method == 'dropCalendarFile' && call.arguments is String) {
      drop?.call(call.arguments as String);
    }
    if (call.method == 'calendarFilesAvailable') open?.call();
    return null;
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
