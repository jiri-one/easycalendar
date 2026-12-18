import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'event_index.dart';
import 'icalendar.dart';
import 'invitation.dart' show calendarAddress;
import 'medication_metadata.dart';

export 'reminder_text.dart' show reminderText;

class Reminder {
  Reminder({
    required this.event,
    required this.trigger,
    required this.alarmIdentity,
    this.isEvening = false,
  });

  final CalendarEvent event;
  final DateTime trigger;
  final String alarmIdentity;
  final bool isEvening;

  late final List<String?> _occurrence = [
    event.calendar.href.toString(),
    event.source?.resource.href.toString(),
    event.source?.uid,
    (event.source?.anchor ?? event.start).toUtc().toIso8601String(),
  ];

  late final String occurrence = jsonEncode(_occurrence);
  late final String _occurrencePrefix =
      '${occurrence.substring(0, occurrence.length - 1)},';

  late final String key = jsonEncode([
    ..._occurrence,
    alarmIdentity,
    trigger.toUtc().toIso8601String(),
  ]);

  bool ownsAlarmKey(String key) => key.startsWith(_occurrencePrefix);

  static DateTime? triggerInKey(String key) {
    try {
      final fields = jsonDecode(key);
      return fields is List && fields.lastOrNull is String
          ? DateTime.tryParse(fields.last as String)
          : null;
    } on FormatException {
      return null;
    }
  }

  late final bool isDose =
      !isEvening &&
      event.source != null &&
      isMedicationDose(event.source!.master);

  bool get canEndSeries =>
      event.kind == EventKind.event &&
      event.calendar.writable &&
      !isDose &&
      !isEvening &&
      event.source?.recurring == true &&
      !event.source!.hasParticipants;

  DateTime eventEnd(tz.Location zone) => event.allDay
      ? IcalDate(dayOf(event.end), zone, allDay: false).instant()!.toUtc()
      : event.end.toUtc();
}

const _maxOffset = Duration(days: 3660);
const _maxFirings = 1000;
const _maxSeriesOccurrences = 10000;
const _maxSeriesFirings = 10000;
const _maxWindowSpan = Duration(days: 32);
const _maxComponentAlarms = 256;
// An evening alarm can precede its dose by nearly 48 hours, a day beyond the catch-up window.
const _eveningReach = Duration(hours: 24);

List<Reminder> scheduleReminders(
  CalendarSnapshot snapshot,
  tz.Location zone, {
  required DateTime from,
  required DateTime until,
  Set<String> addresses = const {},
}) {
  if (!from.isBefore(until)) return [];
  final ownAddresses = addresses.map(_address).toSet();
  final reminders = <String, Reminder>{};
  final localFrom = tz.TZDateTime.from(from, zone);
  final localUntil = tz.TZDateTime.from(until, zone);
  final wallFrom = wallIn(from, zone).subtract(const Duration(days: 1));
  final wallUntil = wallIn(until, zone).add(const Duration(days: 1));

  collectSeries:
  for (final series in EventIndex(snapshot, zone, includeHidden: true).series) {
    final alarms = <IcalComponent, List<_Alarm>>{
      for (final node in series.components)
        node: [
          for (final alarm
              in node.components('VALARM').take(_maxComponentAlarms))
            ?_Alarm.read(alarm),
        ],
    };
    final reach =
        alarms.values.any((nodeAlarms) => nodeAlarms.any((a) => a.evening))
        ? _eveningReach
        : Duration.zero;
    final seriesFrom = from.subtract(reach);
    final seriesLocalFrom = localFrom.subtract(reach);
    var firings = _maxSeriesFirings;
    void add(CalendarEvent event, _Alarm alarm, DateTime trigger) {
      if (trigger.isBefore(alarm.evening ? seriesFrom : from) ||
          !trigger.isBefore(until)) {
        return;
      }
      final evening = alarm.evening && isMedicationDose(event.source!.master);
      final reminder = Reminder(
        event: event,
        trigger: trigger.toUtc(),
        alarmIdentity: evening ? 'evening' : alarm.identity,
        isEvening: evening,
      );
      reminders[reminder.key] = reminder;
      firings--;
    }

    final absolute = <IcalComponent, List<_Alarm>>{};
    final offsets = <Duration>{};
    for (final entry in alarms.entries) {
      for (final alarm in entry.value) {
        if (alarm.absolute case final anchor?) {
          if (alarm
              .offsetsIn(
                seriesFrom.difference(anchor),
                until.difference(anchor),
              )
              .isNotEmpty) {
            absolute.putIfAbsent(entry.key, () => []).add(alarm);
          }
        } else {
          offsets.addAll(alarm.offsets);
        }
      }
    }

    // An absolute alarm fires once, even on an indefinitely recurring event.
    if (absolute.isNotEmpty) {
      for (final original in series.originals) {
        final source = original.source!;
        final absoluteAlarms = absolute[source.component];
        if (absoluteAlarms == null) continue;
        final event = series.occurrence(source.anchor);
        if (event == null ||
            event.source!.component != source.component ||
            !_eligible(event, ownAddresses)) {
          continue;
        }
        for (final alarm in absoluteAlarms) {
          final anchor = alarm.absolute!;
          for (final offset in alarm.offsetsIn(
            seriesFrom.difference(anchor),
            until.difference(anchor),
          )) {
            add(event, alarm, anchor.add(offset));
            if (firings == 0) continue collectSeries;
          }
        }
      }
    }

    // The extra civil day covers changes between elapsed and local wall time.
    final ranges = _mergeWindows({
      for (final offset in offsets)
        (
          shiftDays(dayOf(seriesLocalFrom.subtract(offset)), -1),
          shiftDays(dayOf(localUntil.subtract(offset)), 2),
        ),
    });
    final today = dayOf(localFrom);
    ranges.sort((a, b) => _distance(a, today).compareTo(_distance(b, today)));
    var remaining = _maxSeriesOccurrences;
    for (final (first, last) in ranges) {
      if (remaining <= 0) break;
      for (final event in series.between(first, last).take(remaining)) {
        remaining--;
        if (!_eligible(event, ownAddresses)) continue;
        for (final alarm in alarms[event.source!.component] ?? <_Alarm>[]) {
          if (alarm.absolute != null) continue;
          final base = alarm.relatedEnd ? event.end : event.start;
          final earliest = event.allDay ? wallFrom : seriesFrom;
          final latest = event.allDay ? wallUntil : until;
          for (final offset in alarm.offsetsIn(
            earliest.difference(base),
            latest.difference(base),
          )) {
            final trigger = event.allDay
                ? IcalDate(
                    dayOf(base).add(offset),
                    zone,
                    allDay: false,
                  ).instant()!
                : base.toUtc().add(offset);
            add(event, alarm, trigger);
            if (firings == 0) continue collectSeries;
          }
        }
      }
    }
  }
  return reminders.values.toList()..sort((a, b) {
    final order = a.trigger.compareTo(b.trigger);
    return order == 0 ? a.key.compareTo(b.key) : order;
  });
}

String _address(String value) =>
    (calendarAddress(value.trim()) ?? value.trim()).toLowerCase();

bool _eligible(CalendarEvent event, Set<String> addresses) {
  if (event.cancelled || event.doseTaken) return false;
  final source = event.source!;
  final node = source.component.property('ATTENDEE') == null
      ? source.master
      : source.component;
  return !node
      .properties('ATTENDEE')
      .any(
        (attendee) =>
            addresses.contains(_address(attendee.rawValue)) &&
            attendee.parameter('PARTSTAT')?.toUpperCase() == 'DECLINED',
      );
}

List<(DateTime, DateTime)> _mergeWindows(Set<(DateTime, DateTime)> windows) {
  final ordered = windows.toList()..sort((a, b) => a.$1.compareTo(b.$1));
  final merged = <(DateTime, DateTime)>[];
  for (final window in ordered) {
    if (merged.isEmpty ||
        window.$1.isAfter(merged.last.$2) ||
        window.$2.difference(merged.last.$1) > _maxWindowSpan) {
      merged.add(window);
    } else if (window.$2.isAfter(merged.last.$2)) {
      merged[merged.length - 1] = (merged.last.$1, window.$2);
    }
  }
  return merged;
}

int _distance((DateTime, DateTime) window, DateTime day) =>
    day.isBefore(window.$1)
    ? window.$1.difference(day).inDays
    : day.isAfter(window.$2)
    ? day.difference(window.$2).inDays
    : 0;

class _Alarm {
  _Alarm(
    this.identity,
    this.absolute,
    this.relatedEnd,
    this.offsets,
    this.evening,
  );

  final String identity;
  final DateTime? absolute;
  final bool relatedEnd;
  final List<Duration> offsets;
  final bool evening;

  Iterable<Duration> offsetsIn(Duration from, Duration until) sync* {
    var low = 0;
    var high = offsets.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (offsets[middle] < from) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    for (
      var index = low;
      index < offsets.length && offsets[index] < until;
      index++
    ) {
      yield offsets[index];
    }
  }

  static _Alarm? read(IcalComponent node) {
    final action = node.property('ACTION')?.rawValue.toUpperCase();
    if (action != 'DISPLAY' && action != 'AUDIO') return null;
    final trigger = node.property('TRIGGER');
    if (trigger == null) return null;
    final type = trigger.parameter('VALUE')?.toUpperCase() ?? 'DURATION';
    final related = trigger.parameter('RELATED')?.toUpperCase() ?? 'START';
    DateTime? absolute;
    var offset = Duration.zero;
    if (type == 'DATE-TIME') {
      if (!trigger.rawValue.endsWith('Z')) return null;
      try {
        absolute = IcalDate.parse(
          trigger.rawValue,
          tz.UTC,
          dateOnly: false,
        ).instant();
      } on FormatException {
        return null;
      }
    } else if (type == 'DURATION' && (related == 'START' || related == 'END')) {
      final duration = _signedDuration(trigger.rawValue);
      if (duration == null) return null;
      offset = duration;
    } else {
      return null;
    }
    final interval = _signedDuration(node.property('DURATION')?.rawValue ?? '');
    final repeats = node.property('REPEAT')?.rawValue ?? '';
    final count =
        interval != null &&
            interval > Duration.zero &&
            RegExp(r'^\+?\d+$').hasMatch(repeats)
        ? (int.tryParse(repeats) ?? _maxFirings).clamp(0, _maxFirings - 1)
        : 0;
    final offsets = [offset];
    for (var index = 1; index <= count; index++) {
      final next = offset + interval! * index;
      if (next.abs() > _maxOffset) break;
      offsets.add(next);
    }
    final uid =
        node.property('UID')?.rawValue ??
        node.property('X-EVOLUTION-ALARM-UID')?.rawValue;
    final identity = uid != null
        ? 'uid:$uid'
        : sha256
              .convert(
                utf8.encode(
                  jsonEncode([
                    action,
                    absolute?.toIso8601String(),
                    related,
                    offset.inSeconds,
                    interval?.inSeconds,
                    count,
                  ]),
                ),
              )
              .toString();
    return _Alarm(
      identity,
      absolute,
      related == 'END',
      offsets,
      isEveningAlarm(node),
    );
  }
}

Duration? _signedDuration(String raw) {
  if (raw.length > 100) return null;
  final value = raw.toUpperCase();
  final match = _durationPattern.firstMatch(value);
  if (match == null || !RegExp(r'\d').hasMatch(value) || value.endsWith('T')) {
    return null;
  }
  const seconds = [604800, 86400, 3600, 60, 1];
  var total = BigInt.zero;
  for (var index = 0; index < seconds.length; index++) {
    total +=
        BigInt.parse(match[index + 2] ?? '0') * BigInt.from(seconds[index]);
    if (total > BigInt.from(_maxOffset.inSeconds)) return null;
  }
  return Duration(seconds: total.toInt() * (match[1] == '-' ? -1 : 1));
}

final _durationPattern = RegExp(
  r'^([+-]?)P(?:(\d+)W|(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?)$',
);
