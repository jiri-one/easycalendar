import 'dart:io';

import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar_time.dart';
import '../platform/linux_time_zone.dart';
import 'errors.dart';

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
