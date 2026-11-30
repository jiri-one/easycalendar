import 'package:timezone/timezone.dart' as tz;

import 'calendar_time.dart';
import 'icalendar.dart';
import 'recurrence.dart';

class CalendarZones {
  CalendarZones(IcalComponent root)
    : _definitions = {
        for (final zone in root.components('VTIMEZONE'))
          if (zone.property('TZID') case final id?) id.text: zone,
      };

  final Map<String, IcalComponent> _definitions;
  bool get hasDefinitions => _definitions.isNotEmpty;
  final _resolved = <String, tz.Location?>{};

  tz.Location? resolve(String id) => _resolved.putIfAbsent(id, () {
    final iana = resolveIanaZone(id);
    if (iana != null) return iana;
    final definition = _definitions[id];
    if (definition != null) {
      final location = definition.property('X-LIC-LOCATION')?.text;
      if (location != null && resolveIanaZone(location) != null) {
        return resolveIanaZone(location);
      }
      try {
        final embedded = _embedded(id, definition);
        if (embedded != null) return embedded;
      } on FormatException {
        return resolveCalendarZone(id);
      }
    }
    return resolveCalendarZone(id);
  });

  IcalDate date(IcalProperty property, tz.Location local, [String? value]) {
    final id = property.parameter('TZID');
    return IcalDate.parse(
      value ?? property.rawValue,
      local,
      tzid: id,
      dateOnly: property.parameter('VALUE')?.toUpperCase() == 'DATE'
          ? true
          : null,
      namedZone: id == null ? null : resolve(id),
    );
  }

  tz.Location? _embedded(String id, IcalComponent definition) {
    final transitions = <DateTime, (Duration, tz.TimeZone)>{};
    final budget = ExpansionBudget();
    for (final node in definition.children.whereType<IcalComponent>()) {
      if (node.name != 'STANDARD' && node.name != 'DAYLIGHT') continue;
      final raw = node.property('DTSTART')?.rawValue;
      if (raw == null) throw const FormatException('Missing observance start');
      final start = IcalDate.parse(raw, tz.UTC);
      final from = _offset(node.property('TZOFFSETFROM'));
      final to = _offset(node.property('TZOFFSETTO'));
      final next = tz.TimeZone(
        to,
        isDst: node.name == 'DAYLIGHT',
        abbreviation: node.property('TZNAME')?.text ?? id,
      );
      void add(DateTime wall) =>
          transitions[wall.subtract(from)] = (from, next);
      add(start.wall);
      for (final property in node.properties('RDATE')) {
        for (final date in property.rawValue.split(',')) {
          if (!budget.take()) {
            throw const FormatException('Too many observances');
          }
          add(IcalDate.parse(date, tz.UTC).wall);
        }
      }
      for (final property in node.properties('RRULE')) {
        final priorZone = tz.Location(id, [], [], [
          tz.TimeZone(from, isDst: false, abbreviation: id),
        ]);
        final zoned = IcalDate(start.wall, priorZone, allDay: false);
        final rule = EventRule.parse(property.rawValue, zoned);
        for (final date in rule.starts(
          zoned,
          zoned.instant()!,
          DateTime.utc(10000),
          budget: budget,
        )) {
          add(date.wall);
          if (transitions.length > 30000) {
            throw const FormatException('Too many observances');
          }
        }
        if (budget.truncated) {
          throw const FormatException('Too many observances');
        }
      }
    }
    if (transitions.isEmpty) return null;
    final times = transitions.keys.toList()..sort();
    final zones = [
      tz.TimeZone(transitions[times.first]!.$1, isDst: false, abbreviation: id),
    ];
    return tz.Location(
      id,
      times.map((time) => time.millisecondsSinceEpoch).toList(),
      [for (final time in times) _zoneIndex(zones, transitions[time]!.$2)],
      zones,
    );
  }
}

int _zoneIndex(List<tz.TimeZone> zones, tz.TimeZone zone) {
  final index = zones.indexOf(zone, 1);
  if (index >= 0) return index;
  zones.add(zone);
  return zones.length - 1;
}

Duration _offset(IcalProperty? property) {
  final match = RegExp(r'^([+-])(\d{2})(\d{2})(\d{2})?$')
      .firstMatch(property?.rawValue ?? '');
  if (match == null) throw const FormatException('Invalid observance offset');
  final hours = int.parse(match[2]!);
  final minutes = int.parse(match[3]!);
  final seconds = int.parse(match[4] ?? '0');
  if (hours >= 24 || minutes >= 60 || seconds >= 60) {
    throw const FormatException('Invalid observance offset');
  }
  return Duration(hours: hours, minutes: minutes, seconds: seconds) *
      (match[1] == '-' ? -1 : 1);
}
