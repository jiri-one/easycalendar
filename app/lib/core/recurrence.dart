import 'package:rrule/rrule.dart';
import 'package:timezone/timezone.dart' as tz;

import 'calendar_time.dart';

class EventRule {
  EventRule._(this.rule, this.until, this.count, this.weekStart);

  factory EventRule.parse(String raw, IcalDate start) {
    final parts = <String, String>{};
    for (final part in raw.toUpperCase().split(';')) {
      final equal = part.indexOf('=');
      if (equal < 1) throw const FormatException('Invalid recurrence rule');
      parts[part.substring(0, equal)] = part.substring(equal + 1);
    }
    final weekStartText = parts.remove('WKST') ?? 'MO';
    final weekStart =
        ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'].indexOf(weekStartText) + 1;
    final cutoff = parts.remove('UNTIL');
    final until = cutoff == null
        ? null
        : IcalDate.parse(cutoff, start.zone).instant();
    final quantity = parts.remove('COUNT');
    final count = quantity == null ? null : int.parse(quantity);
    final interval = int.tryParse(parts['INTERVAL'] ?? '1');
    if (weekStart == 0 ||
        count != null && count < 1 ||
        interval == null ||
        interval < 1) {
      throw const FormatException('Invalid recurrence rule');
    }
    final rule = RecurrenceRule.fromString(
      'RRULE:${parts.entries.map((part) => '${part.key}=${part.value}').join(';')}',
    );
    if (weekStart != DateTime.monday && rule.hasByWeeks) {
      throw const FormatException('Non-Monday week numbers are unsupported');
    }
    return EventRule._(rule, until, count, weekStart);
  }

  final RecurrenceRule rule;
  final DateTime? until;
  final int? count;
  final int weekStart;

  bool matchesStart(IcalDate start) {
    final end = start.wall.add(const Duration(seconds: 1));
    final dates =
        rule.frequency == Frequency.weekly && weekStart != DateTime.monday
        ? _weekly(start.wall, start.wall, end)
        : rule.getInstances(
            start: start.wall,
            after: start.wall,
            includeAfter: true,
            before: end,
          );
    return dates.contains(start.wall);
  }

  Iterable<IcalDate> starts(IcalDate start, DateTime from, DateTime to) sync* {
    var endWall = start.allDay
        ? to
        : wallClock(tz.TZDateTime.from(to, start.zone));
    if (until case final DateTime last) {
      final cutoff = start.allDay
          ? last
          : wallClock(tz.TZDateTime.from(last, start.zone));
      if (cutoff.isBefore(endWall)) {
        endWall = cutoff.add(const Duration(seconds: 1));
      }
    }
    if (!endWall.isAfter(start.wall) || count == 1) return;
    final fromWall = start.allDay
        ? from
        : wallClock(tz.TZDateTime.from(from, start.zone));
    final lower = count == null && fromWall.isAfter(start.wall)
        ? fromWall
        : start.wall;
    final candidates =
        rule.frequency == Frequency.weekly && weekStart != DateTime.monday
        ? _weekly(start.wall, lower, endWall)
        : rule.getInstances(
            start: start.wall,
            after: lower,
            includeAfter: true,
            before: endWall,
          );

    var accepted = 1;
    for (final wall in candidates) {
      if (!wall.isAfter(start.wall)) continue;
      final candidate = start.at(wall);
      final instant = candidate.instant(omitGap: true);
      if (instant == null || (until?.isBefore(instant) ?? false)) continue;
      accepted++;
      if (count != null && accepted > count!) break;
      if (!instant.isBefore(from) && instant.isBefore(to)) yield candidate;
    }
  }

  Iterable<DateTime> _weekly(
    DateTime start,
    DateTime lower,
    DateTime end,
  ) sync* {
    final days = rule.hasByWeekDays
        ? rule.byWeekDays.map((day) => day.day).toSet()
        : {start.weekday};
    final hours = rule.hasByHours ? rule.byHours : [start.hour];
    final minutes = rule.hasByMinutes ? rule.byMinutes : [start.minute];
    final seconds = rule.hasBySeconds ? rule.bySeconds : [start.second];
    final period = Duration(days: 7 * rule.actualInterval);
    final anchor = weekOf(start, weekStart);
    var week = anchor.add(
      period * (lower.difference(anchor).inDays ~/ period.inDays),
    );
    while (week.isBefore(end)) {
      final instances = <DateTime>{};
      for (var i = 0; i < 7; i++) {
        final day = shiftDays(week, i);
        if (!days.contains(day.weekday) ||
            rule.hasByMonths && !rule.byMonths.contains(day.month)) {
          continue;
        }
        for (final hour in hours) {
          for (final minute in minutes) {
            for (final second in seconds) {
              if (second < 60) {
                instances.add(
                  DateTime.utc(
                    day.year,
                    day.month,
                    day.day,
                    hour,
                    minute,
                    second,
                  ),
                );
              }
            }
          }
        }
      }
      final sorted = instances.toList()..sort();
      final selected = rule.hasBySetPositions
          ? (<DateTime>{
              for (final position in rule.bySetPositions)
                if (position != 0 && position.abs() <= sorted.length)
                  sorted[position > 0
                      ? position - 1
                      : sorted.length + position],
            }.toList()..sort())
          : sorted;
      for (final instance in selected) {
        if (!instance.isBefore(lower) && instance.isBefore(end)) yield instance;
      }
      week = week.add(period);
    }
  }
}
