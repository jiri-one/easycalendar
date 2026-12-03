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
  const Reminder({
    required this.event,
    required this.trigger,
    required this.alarmIdentity,
  });

  final CalendarEvent event;
  final DateTime trigger;
  final String alarmIdentity;

  String get key => jsonEncode([
    event.calendar.href.toString(),
    event.source?.resource.href.toString(),
    event.source?.uid,
    (event.source?.anchor ?? event.start).toUtc().toIso8601String(),
    alarmIdentity,
    trigger.toUtc().toIso8601String(),
  ]);

  bool get isDose =>
      event.source != null && isMedicationDose(event.source!.master);

  DateTime eventEnd(tz.Location zone) => event.allDay
      ? IcalDate(dayOf(event.end), zone, allDay: false).instant()!.toUtc()
      : event.end.toUtc();
}

const _maxOffset = Duration(days: 3660);
const _maxFirings = 1000;
const _maxSeriesOccurrences = 10000;
const _maxWindowSpan = Duration(days: 32);
const _maxComponentAlarms = 256;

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
  bool due(DateTime at) => !at.isBefore(from) && at.isBefore(until);

  void add(CalendarEvent event, _Alarm alarm, DateTime trigger) {
    if (!due(trigger)) return;
    final reminder = Reminder(
      event: event,
      trigger: trigger.toUtc(),
      alarmIdentity: alarm.identity,
    );
    reminders[reminder.key] = reminder;
  }

  for (final series in EventIndex(snapshot, zone, includeHidden: true).series) {
    final alarms = <IcalComponent, List<_Alarm>>{
      for (final node in series.components)
        node: [
          for (final alarm
              in node.components('VALARM').take(_maxComponentAlarms))
            ?_Alarm.read(alarm),
        ],
    };
    if (alarms.values.every((items) => items.isEmpty)) continue;

    // An absolute alarm fires once, even on an indefinitely recurring event.
    for (final original in series.originals) {
      final absoluteAlarms = alarms[original.source!.component]!.where(
        (alarm) => alarm.absolute != null,
      );
      if (absoluteAlarms.isEmpty) continue;
      final event = series.occurrence(original.source!.anchor);
      if (event == null ||
          event.source!.component != original.source!.component) {
        continue;
      }
      if (!_eligible(event, ownAddresses)) continue;
      for (final alarm in absoluteAlarms) {
        for (final offset in alarm.offsets) {
          add(event, alarm, alarm.absolute!.add(offset));
        }
      }
    }

    final windows = <(DateTime, DateTime)>{};
    for (final alarm in alarms.values.expand((items) => items)) {
      if (alarm.absolute != null) continue;
      for (final offset in alarm.offsets) {
        // The extra civil day covers UTC offsets and local DST arithmetic.
        windows.add((
          shiftDays(dayOf(tz.TZDateTime.from(from, zone).subtract(offset)), -1),
          shiftDays(dayOf(tz.TZDateTime.from(until, zone).subtract(offset)), 2),
        ));
      }
    }
    final ranges = _mergeWindows(windows);
    final today = dayOf(tz.TZDateTime.from(from, zone));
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
          final earliest = event.allDay
              ? wallIn(from, zone).subtract(const Duration(days: 1))
              : from;
          final latest = event.allDay
              ? wallIn(until, zone).add(const Duration(days: 1))
              : until;
          for (final offset in alarm.offsets) {
            final shifted = base.toUtc().add(offset);
            if (shifted.isBefore(earliest) || !shifted.isBefore(latest)) {
              continue;
            }
            final trigger = event.allDay
                ? IcalDate(
                    dayOf(base).add(offset),
                    zone,
                    allDay: false,
                  ).instant()!
                : shifted;
            add(event, alarm, trigger);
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
  _Alarm(this.identity, this.absolute, this.relatedEnd, this.offsets);

  final String identity;
  final DateTime? absolute;
  final bool relatedEnd;
  final List<Duration> offsets;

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
    return _Alarm(identity, absolute, related == 'END', offsets);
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
