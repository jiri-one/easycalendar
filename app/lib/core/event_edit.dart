import 'dart:convert';
import 'dart:math';

import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'calendar_zones.dart';
import 'icalendar.dart';
import 'medication_metadata.dart';

enum EditScope { only, following, all }

class UnsupportedEventEdit implements Exception {
  const UnsupportedEventEdit();
}

class DetachedOccurrences implements Exception {
  const DetachedOccurrences(this.occurrences);

  // Serialized, so a confirmation covers exactly the occurrences it was asked about.
  final Set<String> occurrences;

  int get count => occurrences.length;
}

String randomCalendarUid() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class EventTimes {
  const EventTimes(
    this.start,
    this.end, {
    required this.allDay,
    this.tzid,
    this.utc = false,
    this.zones,
  });

  factory EventTimes.forEvent(CalendarEvent event, tz.Location local) {
    final source = event.source;
    final node = source?.component;
    final start =
        node?.property('DTSTART') ?? source?.master.property('DTSTART');
    final tzid = start?.parameter('TZID');
    final utc = start?.rawValue.endsWith('Z') ?? false;
    final zones = source == null
        ? null
        : CalendarZones(source.resource.parse().calendars.single);
    final zone = zoneFor(tzid, local: local, utc: utc, zones: zones) ?? local;
    return EventTimes(
      event.allDay ? dayOf(event.start) : wallIn(event.start, zone),
      event.allDay ? dayOf(event.end) : wallIn(event.end, zone),
      allDay: event.allDay,
      tzid: tzid,
      utc: utc,
      zones: zones,
    );
  }

  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String? tzid;
  final bool utc;
  final CalendarZones? zones;

  tz.Location? location(tz.Location local) =>
      zoneFor(tzid, local: local, utc: utc, zones: zones);

  bool get valid =>
      start.year >= 1 &&
      end.year <= 9999 &&
      (allDay ? end.isAfter(start) : !end.isBefore(start));

  String value(DateTime date) =>
      icalDateValue(date, allDay: allDay, utc: utc && !allDay);

  String header(String name, [IcalProperty? previous]) {
    final previousDate = previous?.parameter('VALUE')?.toUpperCase() == 'DATE';
    final previousZone = previous?.parameter('TZID');
    if (previous != null &&
        previousDate == allDay &&
        previousZone == (allDay ? null : tzid)) {
      return previous.header;
    }
    if (allDay) return '$name;VALUE=DATE';
    if (tzid == null || utc) return name;
    final zone = tzid!.replaceAll('^', '^^').replaceAll('"', "^'");
    return '$name;TZID=${RegExp(r"[:,;]").hasMatch(zone) ? '"$zone"' : zone}';
  }
}

class EventDraft {
  const EventDraft({
    required this.calendar,
    required this.times,
    this.title = '',
    this.location = '',
    this.notes = '',
    this.rule,
    this.alarms = const [],
    this.kind = EventKind.event,
    this.birthYear,
    this.medication,
    this.dose,
  });

  final Uri calendar;
  final EventTimes times;
  final String title;
  final String location;
  final String notes;
  final String? rule;
  final List<EventAlarm> alarms;
  final EventKind kind;
  final int? birthYear;
  final MedicationState? medication;
  final MedicationDetail? dose;

  factory EventDraft.forEvent(
    CalendarEvent event,
    tz.Location zone, {
    EventKind? kind,
  }) {
    final source = event.source;
    return EventDraft(
      calendar: event.calendar.href,
      times: EventTimes.forEvent(event, zone),
      title: event.title,
      location: event.location,
      notes: event.notes,
      rule: source?.master.property('RRULE')?.rawValue,
      alarms: [
        for (final alarm
            in source?.component.components('VALARM') ??
                const <IcalComponent>[])
          EventAlarm.existing(alarm),
      ],
      kind: kind ?? event.kind,
      birthYear: event.birthYear,
    );
  }

  EventDraft withTimes(EventTimes times) => EventDraft(
    calendar: calendar,
    times: times,
    title: title,
    location: location,
    notes: notes,
    rule: rule,
    alarms: alarms,
    kind: kind,
    birthYear: birthYear,
    medication: medication,
    dose: dose,
  );
}

const eveningAlarmProperty = 'X-EASYCALENDAR-EVENING-REMINDER';

bool isEveningAlarm(IcalComponent alarm) =>
    alarm.property(eveningAlarmProperty)?.rawValue.toUpperCase() == 'TRUE';

class EventAlarm {
  const EventAlarm.before(this.before, {this.evening = false})
    : original = null;
  const EventAlarm.existing(this.original) : before = null, evening = false;

  final Duration? before;
  final bool evening;
  final IcalComponent? original;

  String? get action => original?.property('ACTION')?.rawValue;
  IcalProperty? get trigger => original?.property('TRIGGER');

  IcalComponent component(String title) {
    final node = original;
    if (node != null) return node;
    final offset = before!;
    // A reminder on an all-day event's own day fires after the midnight it starts at.
    final duration = offset == Duration.zero
        ? 'PT0S'
        : '${offset.isNegative ? '' : '-'}${icalDuration(offset.abs(), elapsed: evening)}';
    return IcalComponent.create('VALARM', [
      IcalProperty.value('ACTION', 'DISPLAY'),
      IcalProperty.value('DESCRIPTION', escapeIcalText(title)),
      IcalProperty.value('TRIGGER', duration),
      if (evening) IcalProperty.value(eveningAlarmProperty, 'TRUE'),
    ]);
  }
}

List<EventAlarm> decodeDefaultAlarms(String? encoded, {required bool allDay}) {
  if (encoded == null) return [];
  try {
    final values = jsonDecode(encoded);
    if (values is! List) return [];
    return [
      for (final seconds in values.whereType<int>())
        if (seconds >= 0 || allDay && seconds > -Duration.secondsPerDay)
          EventAlarm.before(Duration(seconds: seconds)),
    ];
  } on FormatException {
    return [];
  }
}

String icalDuration(
  Duration duration, {
  bool allDay = false,
  bool elapsed = false,
}) {
  if (allDay ||
      !elapsed && duration.inDays > 0 && duration.inSeconds % 86400 == 0) {
    return 'P${duration.inDays}D';
  }
  final hours = duration.inHours;
  final minutes = duration.inMinutes % 60;
  final seconds = duration.inSeconds % 60;
  return 'PT${hours == 0 ? '' : '${hours}H'}${minutes == 0 ? '' : '${minutes}M'}'
      '${seconds != 0 || duration == Duration.zero ? '${seconds}S' : ''}';
}

IcalComponent ianaVtimezone(tz.Location zone, DateTime date) {
  final baseline = DateTime.utc(max(1, date.year - 2));
  final from = baseline.millisecondsSinceEpoch;
  final transitions = <(tz.TimeZone, tz.TimeZone), List<DateTime>>{};
  final initial = zone.timeZone(from);
  transitions[(initial, initial)] = [baseline.add(initial.offset)];
  for (var index = 0; index < zone.transitionAt.length; index++) {
    final instant = zone.transitionAt[index];
    if (instant <= from ||
        instant >= DateTime.utc(9999).millisecondsSinceEpoch) {
      continue;
    }
    final before = zone.timeZone(instant - 1);
    final after = zone.zones[zone.transitionZone[index]];
    if (before == after) continue;
    transitions
        .putIfAbsent((before, after), () => [])
        .add(
          DateTime.fromMillisecondsSinceEpoch(
            instant,
            isUtc: true,
          ).add(before.offset),
        );
  }
  return IcalComponent.create('VTIMEZONE', [
    IcalProperty.value('TZID', escapeIcalText(zone.name)),
    for (final MapEntry(key: (old, next), value: dates) in transitions.entries)
      IcalComponent.create(next.isDst ? 'DAYLIGHT' : 'STANDARD', [
        IcalProperty.value('DTSTART', icalDateValue(dates.first)),
        IcalProperty.value('TZOFFSETFROM', _utcOffset(old.offset)),
        IcalProperty.value('TZOFFSETTO', _utcOffset(next.offset)),
        IcalProperty.value('TZNAME', escapeIcalText(next.abbreviation)),
        if (dates.length > 1)
          IcalProperty.value(
            'RDATE',
            dates.skip(1).map((date) => icalDateValue(date)).join(','),
          ),
      ]),
  ]);
}

String _utcOffset(Duration offset) {
  String two(int value) => value.toString().padLeft(2, '0');
  final value = offset.abs();
  final seconds = value.inSeconds % 60;
  return '${offset.isNegative ? '-' : '+'}${two(value.inHours)}${two(value.inMinutes % 60)}'
      '${seconds == 0 ? '' : two(seconds)}';
}

IcalComponent withEventZone(
  IcalComponent calendar,
  EventTimes times,
  tz.Location local,
) {
  if (times.allDay ||
      times.utc ||
      times.tzid != local.name ||
      calendar
          .components('VTIMEZONE')
          .any((node) => node.property('TZID')?.rawValue == local.name)) {
    return calendar;
  }
  final events = calendar.children.toList();
  final firstEvent = events.indexWhere(
    (node) => node is IcalComponent && node.name == 'VEVENT',
  );
  events.insert(
    firstEvent < 0 ? events.length : firstEvent,
    ianaVtimezone(local, times.start),
  );
  return calendar.withChildren(events);
}
