import 'dart:math' as math;

import 'package:timezone/timezone.dart' as tz;

import 'calendar_zones.dart';

DateTime dayOf(DateTime value) =>
    DateTime.utc(value.year, value.month, value.day);

DateTime wallClock(DateTime value) => DateTime.utc(
  value.year,
  value.month,
  value.day,
  value.hour,
  value.minute,
  value.second,
);

DateTime wallIn(DateTime instant, tz.Location zone) =>
    wallClock(tz.TZDateTime.from(instant, zone));

int daysInMonth(int year, int month) => DateTime.utc(year, month + 1, 0).day;

DateTime shiftDays(DateTime day, int days) =>
    DateTime.utc(day.year, day.month, day.day + days);

DateTime shiftMonths(DateTime day, int months) => DateTime.utc(
  day.year,
  day.month + months,
  math.min(day.day, daysInMonth(day.year, day.month + months)),
);

DateTime weekOf(DateTime day, int firstWeekday) =>
    shiftDays(day, -((day.weekday - firstWeekday) % 7));

tz.Location? resolveCalendarZone(String id) {
  final cleaned = id.trim().replaceFirst(RegExp(r'^/'), '');
  return resolveIanaZone(cleaned) ??
      tz.timeZoneDatabase.locations[_windowsZones[cleaned.toLowerCase()]];
}

tz.Location? resolveIanaZone(String id) {
  final parts = id.trim().split('/');
  for (var index = 0; index < parts.length; index++) {
    final name = parts.skip(index).join('/');
    if (tz.timeZoneDatabase.locations[name] case final tz.Location zone) {
      return zone;
    }
  }
  return null;
}

const _windowsZones = {
  'utc': 'Etc/UTC',
  'dateline standard time': 'Etc/GMT+12',
  'hawaiian standard time': 'Pacific/Honolulu',
  'alaskan standard time': 'America/Anchorage',
  'pacific standard time': 'America/Los_Angeles',
  'pacific standard time (mexico)': 'America/Tijuana',
  'us mountain standard time': 'America/Phoenix',
  'mountain standard time': 'America/Denver',
  'central standard time': 'America/Chicago',
  'central standard time (mexico)': 'America/Mexico_City',
  'eastern standard time': 'America/New_York',
  'us eastern standard time': 'America/Indianapolis',
  'atlantic standard time': 'America/Halifax',
  'newfoundland standard time': 'America/St_Johns',
  'sa eastern standard time': 'America/Cayenne',
  'e. south america standard time': 'America/Sao_Paulo',
  'argentina standard time': 'America/Buenos_Aires',
  'pacific sa standard time': 'America/Santiago',
  'sa pacific standard time': 'America/Bogota',
  'greenwich standard time': 'Atlantic/Reykjavik',
  'azores standard time': 'Atlantic/Azores',
  'gmt standard time': 'Europe/London',
  'morocco standard time': 'Africa/Casablanca',
  'w. europe standard time': 'Europe/Berlin',
  'central europe standard time': 'Europe/Budapest',
  'central european standard time': 'Europe/Warsaw',
  'romance standard time': 'Europe/Paris',
  'e. europe standard time': 'Europe/Chisinau',
  'fle standard time': 'Europe/Kyiv',
  'gtb standard time': 'Europe/Bucharest',
  'south africa standard time': 'Africa/Johannesburg',
  'egypt standard time': 'Africa/Cairo',
  'turkey standard time': 'Europe/Istanbul',
  'israel standard time': 'Asia/Jerusalem',
  'russian standard time': 'Europe/Moscow',
  'arab standard time': 'Asia/Riyadh',
  'arabian standard time': 'Asia/Dubai',
  'iran standard time': 'Asia/Tehran',
  'pakistan standard time': 'Asia/Karachi',
  'india standard time': 'Asia/Kolkata',
  'nepal standard time': 'Asia/Kathmandu',
  'bangladesh standard time': 'Asia/Dhaka',
  'se asia standard time': 'Asia/Bangkok',
  'singapore standard time': 'Asia/Singapore',
  'china standard time': 'Asia/Shanghai',
  'taipei standard time': 'Asia/Taipei',
  'korea standard time': 'Asia/Seoul',
  'tokyo standard time': 'Asia/Tokyo',
  'w. australia standard time': 'Australia/Perth',
  'cen. australia standard time': 'Australia/Adelaide',
  'aus central standard time': 'Australia/Darwin',
  'e. australia standard time': 'Australia/Brisbane',
  'aus eastern standard time': 'Australia/Sydney',
  'tasmania standard time': 'Australia/Hobart',
  'new zealand standard time': 'Pacific/Auckland',
};

String icalDateValue(DateTime date, {bool allDay = false, bool utc = false}) {
  String two(int value) => value.toString().padLeft(2, '0');
  final day =
      '${date.year.toString().padLeft(4, '0')}${two(date.month)}${two(date.day)}';
  return allDay
      ? day
      : '${day}T${two(date.hour)}${two(date.minute)}${two(date.second)}${utc ? 'Z' : ''}';
}

class IcalDate {
  const IcalDate(this.wall, this.zone, {required this.allDay});

  static IcalDate parse(
    String raw,
    tz.Location local, {
    String? tzid,
    bool? dateOnly,
    CalendarZones? zones,
  }) {
    final date = dateOnly ?? raw.length == 8;
    final match = (date ? _datePattern : _timePattern).firstMatch(raw);
    if (match == null) throw const FormatException('Invalid iCalendar date');
    int part(int index) => int.parse(match[index]!);
    final year = part(1);
    final month = part(2);
    final day = part(3);
    final hour = date ? 0 : part(4);
    final minute = date ? 0 : part(5);
    final second = date
        ? 0
        : part(6) == 60
        ? 59
        : part(6);
    final wall = DateTime.utc(year, month, day, hour, minute, second);
    if (wall.year != year ||
        wall.month != month ||
        wall.day != day ||
        wall.hour != hour ||
        wall.minute != minute ||
        wall.second != second) {
      throw const FormatException('Invalid iCalendar date');
    }
    final zone =
        zoneFor(
          tzid,
          local: local,
          utc: !date && raw.endsWith('Z'),
          zones: zones,
        ) ??
        local;
    return IcalDate(wall, zone, allDay: date);
  }

  static final _datePattern = RegExp(r'^(\d{4})(\d{2})(\d{2})$');
  static final _timePattern = RegExp(
    r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z?$',
  );

  final DateTime wall;
  final tz.Location zone;
  final bool allDay;

  IcalDate at(DateTime wall) => IcalDate(wall, zone, allDay: allDay);

  IcalDate atInstant(DateTime instant) =>
      at(allDay ? instant.toUtc() : wallIn(instant, zone));

  DateTime? instant({bool omitGap = false}) {
    if (allDay || zone == tz.UTC) return wall;
    final earlier = zone
        .timeZone(wall.subtract(const Duration(days: 1)).millisecondsSinceEpoch)
        .offset;
    final later = zone
        .timeZone(wall.add(const Duration(days: 1)).millisecondsSinceEpoch)
        .offset;
    final possibles = [
      for (final offset in {earlier, later}) wall.subtract(offset),
    ]..sort();
    for (final instant in possibles) {
      if (wallIn(instant, zone) == wall) return instant;
    }
    // RFC 5545 uses the pre-transition offset for an explicit time in a gap.
    return omitGap ? null : wall.subtract(earlier);
  }
}

class IcalDuration {
  const IcalDuration({this.days = 0, this.elapsed = Duration.zero});

  factory IcalDuration.parse(String raw) {
    final value = raw.toUpperCase();
    final match = _pattern.firstMatch(value);
    if (match == null || !RegExp(r'\d').hasMatch(raw) || value.endsWith('T')) {
      throw const FormatException('Invalid iCalendar duration');
    }
    int part(int index) => int.parse(match[index] ?? '0');
    return IcalDuration(
      days: part(1) * 7 + part(2),
      elapsed: Duration(hours: part(3), minutes: part(4), seconds: part(5)),
    );
  }

  static final _pattern = RegExp(
    r'^\+?P(?:(\d+)W|(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?)$',
  );
  final int days;
  final Duration elapsed;

  Duration get approximate => Duration(days: days) + elapsed;

  DateTime end(IcalDate start) =>
      start.at(start.wall.add(Duration(days: days))).instant()!.add(elapsed);
}
