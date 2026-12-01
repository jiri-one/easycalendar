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
  static final _embeddedZones = <(String, String), tz.Location?>{};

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
        final key = (id, definition.serialize());
        if (_embeddedZones.containsKey(key)) return _embeddedZones[key];
        final embedded =
            _EmbeddedLocation.parse(id, definition) ?? resolveCalendarZone(id);
        if (_embeddedZones.length >= 128) {
          _embeddedZones.remove(_embeddedZones.keys.first);
        }
        return _embeddedZones[key] = embedded;
      } on FormatException {
        return resolveCalendarZone(id);
      }
    }
    return resolveCalendarZone(id);
  });

  IcalDate date(IcalProperty property, tz.Location local, [String? value]) =>
      IcalDate.parse(
        value ?? property.rawValue,
        local,
        tzid: property.parameter('TZID'),
        dateOnly: property.parameter('VALUE')?.toUpperCase() == 'DATE'
            ? true
            : null,
        zones: this,
      );

  DateTime? recurrence(IcalComponent event, tz.Location local) {
    final id = event.property('RECURRENCE-ID');
    return id == null ? null : date(id, local).instant();
  }

  String valueAt(IcalProperty format, tz.Location local, DateTime instant) {
    final value = date(format, local).atInstant(instant);
    return icalDateValue(
      value.wall,
      allDay: value.allDay,
      utc: format.rawValue.endsWith('Z'),
    );
  }

  // Only RDATE values can be periods.
  bool lists(
    Iterable<IcalProperty> properties,
    DateTime instant,
    tz.Location local,
  ) => properties.any(
    (property) => icalDateList(property).any(
      (item) =>
          date(
            property,
            local,
            property.name == 'RDATE' ? item.start : item.value,
          ).instant() ==
          instant,
    ),
  );
}

tz.Location? zoneFor(
  String? tzid, {
  required tz.Location local,
  bool utc = false,
  CalendarZones? zones,
  CalendarZones? fallback,
}) => utc
    ? tz.UTC
    : tzid == null
    ? local
    : zones?.resolve(tzid) ??
          fallback?.resolve(tzid) ??
          resolveCalendarZone(tzid);

typedef _Transition = (DateTime, Duration, tz.TimeZone);
typedef _ObservanceRule = (IcalDate, EventRule, Duration, tz.TimeZone);

class _EmbeddedLocation extends tz.Location {
  _EmbeddedLocation(
    String id,
    this.explicit,
    this.rules,
    List<tz.TimeZone> offsets,
  ) : super(id, const [], const [], offsets);

  final List<_Transition> explicit;
  final List<_ObservanceRule> rules;
  final _windows = <int, tz.Location>{};

  static _EmbeddedLocation? parse(String id, IcalComponent definition) {
    final dates = <_Transition>[];
    final rules = <_ObservanceRule>[];
    final offsets = <tz.TimeZone>{};
    for (final node in definition.children.whereType<IcalComponent>()) {
      if (node.name != 'STANDARD' && node.name != 'DAYLIGHT') continue;
      final raw = node.property('DTSTART')?.rawValue;
      if (raw == null) throw const FormatException('Missing observance start');
      final start = IcalDate.parse(raw, tz.UTC);
      final from = _offset(node.property('TZOFFSETFROM'));
      final to = _offset(node.property('TZOFFSETTO'));
      final previous = tz.TimeZone(from, isDst: false, abbreviation: id);
      final next = tz.TimeZone(
        to,
        isDst: node.name == 'DAYLIGHT',
        abbreviation: node.property('TZNAME')?.text ?? id,
      );
      offsets.addAll([previous, next]);
      dates.add((start.wall.subtract(from), from, next));
      for (final property in node.properties('RDATE')) {
        for (final date in property.rawValue.split(',')) {
          if (dates.length == 30000) {
            throw const FormatException('Too many observances');
          }
          dates.add((
            IcalDate.parse(date, tz.UTC).wall.subtract(from),
            from,
            next,
          ));
        }
      }
      for (final property in node.properties('RRULE')) {
        final prior = tz.Location(id, [], [], [previous]);
        final zoned = IcalDate(start.wall, prior, allDay: false);
        rules.add((
          zoned,
          EventRule.parse(property.rawValue, zoned),
          from,
          next,
        ));
      }
    }
    if (dates.isEmpty) return null;
    dates.sort((a, b) => a.$1.compareTo(b.$1));
    return _EmbeddedLocation(id, dates, rules, offsets.toList());
  }

  @override
  tz.TzInstant lookupTimeZone(int millisecondsSinceEpoch) {
    final year = DateTime.fromMillisecondsSinceEpoch(
      millisecondsSinceEpoch,
      isUtc: true,
    ).year;
    final bucket = year - year % 4;
    final window = _windows.putIfAbsent(bucket, () {
      try {
        return _window(bucket);
      } on FormatException {
        return resolveCalendarZone(name) ??
            tz.Location(name, [], [], [
              tz.TimeZone(explicit.first.$2, isDst: false, abbreviation: name),
            ]);
      }
    });
    if (_windows.length > 12) _windows.remove(_windows.keys.first);
    final answer = window.lookupTimeZone(millisecondsSinceEpoch);
    // Keep the lookup boundaries inside the range whose transitions are known.
    final start = DateTime.utc(bucket - 1).millisecondsSinceEpoch;
    final end = DateTime.utc(bucket + 5).millisecondsSinceEpoch;
    return tz.TzInstant(
      answer.timeZone,
      answer.start < start ? start : answer.start,
      answer.end > end ? end : answer.end,
    );
  }

  tz.Location _window(int bucket) {
    final from = DateTime.utc(bucket - 1);
    final to = DateTime.utc(bucket + 5);
    final transitions = <DateTime, (Duration, tz.TimeZone)>{};
    _Transition? prior;
    void add(_Transition transition) {
      final (instant, offset, zone) = transition;
      if (instant.isBefore(from)) {
        if (prior == null || !instant.isBefore(prior!.$1)) prior = transition;
      } else if (instant.isBefore(to)) {
        transitions[instant] = (offset, zone);
      }
    }

    for (final date in explicit) {
      add(date);
    }
    final budget = ExpansionBudget();
    const second = Duration(seconds: 1);
    for (final (start, rule, offset, zone) in rules) {
      for (final date in rule.starts(start, from, to, budget: budget)) {
        add((date.wall.subtract(offset), offset, zone));
        if (transitions.length > 30000) {
          throw const FormatException('Too many observances');
        }
      }
      final first = start.instant()!;
      final until = rule.until?.add(second);
      var right = until != null && until.isBefore(from) ? until : from;
      final after = prior?.$1.add(second);
      final floor = after != null && after.isAfter(first) ? after : first;
      var years = 1;
      while (right.isAfter(floor) && !budget.truncated) {
        final guess = DateTime.utc(right.year - years);
        final left = guess.isBefore(floor) ? floor : guess;
        final last = rule.starts(start, left, right, budget: budget).lastOrNull;
        if (last != null) {
          add((last.wall.subtract(offset), offset, zone));
          break;
        }
        right = left;
        years *= 2;
      }
      if (budget.truncated) throw const FormatException('Too many observances');
    }
    final times = transitions.keys.toList()..sort();
    final initial =
        prior?.$3 ??
        tz.TimeZone(explicit.first.$2, isDst: false, abbreviation: name);
    final offsets = [initial];
    return tz.Location(
      name,
      times.map((time) => time.millisecondsSinceEpoch).toList(),
      [for (final time in times) _zoneIndex(offsets, transitions[time]!.$2)],
      offsets,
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
