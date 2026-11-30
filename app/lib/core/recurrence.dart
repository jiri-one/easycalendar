import 'calendar_time.dart';

enum Frequency { secondly, minutely, hourly, daily, weekly, monthly, yearly }

class ExpansionBudget {
  ExpansionBudget({this.remaining = 1000000});

  int remaining;
  bool truncated = false;

  bool take() {
    if (remaining > 0) {
      remaining--;
      return true;
    }
    truncated = true;
    return false;
  }
}

const _weekdays = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

class EventRule {
  EventRule._(
    this.frequency,
    this.actualInterval,
    this.weekStart,
    this.count,
    this._cutoff,
    this._absoluteUntil,
    this._parts,
    this.byWeekDays,
  );

  factory EventRule.parse(String raw, IcalDate start) {
    const invalid = FormatException('Invalid recurrence rule');
    final parts = <String, String>{};
    for (final part in raw.toUpperCase().split(';')) {
      final equal = part.indexOf('=');
      if (equal < 1) throw invalid;
      final key = part.substring(0, equal);
      if (parts.containsKey(key)) throw invalid;
      parts[key] = part.substring(equal + 1);
    }
    final frequency = Frequency.values
        .asNameMap()[parts.remove('FREQ')?.toLowerCase()];
    final weekStart = _weekdays.indexOf(parts.remove('WKST') ?? 'MO') + 1;
    final interval = int.parse(parts.remove('INTERVAL') ?? '1');
    final countText = parts.remove('COUNT');
    final count = countText == null ? null : int.parse(countText);
    final cutoff = parts.remove('UNTIL');
    if (frequency == null ||
        weekStart == 0 ||
        interval < 1 ||
        interval > 2147483647 ||
        count != null && (count < 1 || cutoff != null)) {
      throw invalid;
    }
    final until = cutoff == null ? null : IcalDate.parse(cutoff, start.zone);
    final byDays = <({int day, int ordinal})>{};
    if (parts.remove('BYDAY') case final days?) {
      for (final day in days.split(',')) {
        final match = RegExp(r'^([+-]?\d+)?([A-Z]{2})$').firstMatch(day);
        if (match == null) throw invalid;
        final weekday = _weekdays.indexOf(match[2]!) + 1;
        final ordinal = int.parse(match[1] ?? '0');
        if (weekday == 0 ||
            ordinal.abs() > 53 ||
            match[1] != null &&
                (ordinal == 0 ||
                    frequency.index < Frequency.monthly.index ||
                    parts.containsKey('BYWEEKNO'))) {
          throw invalid;
        }
        byDays.add((day: weekday, ordinal: ordinal));
      }
    }
    const limits = {
      'BYMONTH': (1, 12),
      'BYWEEKNO': (-53, 53),
      'BYYEARDAY': (-366, 366),
      'BYMONTHDAY': (-31, 31),
      'BYHOUR': (0, 23),
      'BYMINUTE': (0, 59),
      'BYSECOND': (0, 60),
      'BYSETPOS': (-366, 366),
    };
    final values = <String, List<int>>{};
    for (final entry in parts.entries) {
      final limit = limits[entry.key];
      if (limit == null) throw invalid;
      final numbers = <int>{};
      for (final item in entry.value.split(',')) {
        final value = int.parse(item);
        if (value < limit.$1 ||
            value > limit.$2 ||
            value == 0 && limit.$1 < 0) {
          throw invalid;
        }
        // Dart has no leap-second representation.
        numbers.add(entry.key == 'BYSECOND' && value == 60 ? 59 : value);
      }
      values[entry.key] = numbers.toList()..sort();
    }
    if (values.containsKey('BYWEEKNO') && frequency != Frequency.yearly ||
        values.containsKey('BYMONTHDAY') && frequency == Frequency.weekly ||
        values.containsKey('BYYEARDAY') &&
            [
              Frequency.daily,
              Frequency.weekly,
              Frequency.monthly,
            ].contains(frequency)) {
      throw invalid;
    }
    return EventRule._(
      frequency,
      interval,
      weekStart,
      count,
      until,
      cutoff?.endsWith('Z') ?? false,
      values,
      byDays.toList(),
    );
  }

  final Frequency frequency;
  final int actualInterval;
  final int weekStart;
  final int? count;
  final IcalDate? _cutoff;
  final bool _absoluteUntil;
  final Map<String, List<int>> _parts;
  final List<({int day, int ordinal})> byWeekDays;

  DateTime? get until => _cutoff?.instant();
  bool get hasByWeekDays => byWeekDays.isNotEmpty;
  bool get hasByMonths => _parts.containsKey('BYMONTH');
  bool get hasByWeeks => _parts.containsKey('BYWEEKNO');
  bool get hasByYearDays => _parts.containsKey('BYYEARDAY');
  bool get hasByMonthDays => _parts.containsKey('BYMONTHDAY');
  bool get hasByHours => _parts.containsKey('BYHOUR');
  bool get hasByMinutes => _parts.containsKey('BYMINUTE');
  bool get hasBySeconds => _parts.containsKey('BYSECOND');
  bool get hasBySetPositions => _parts.containsKey('BYSETPOS');

  bool matchesStart(IcalDate start) => _walls(
    start.wall,
    start.wall,
    start.wall.add(_second),
    ExpansionBudget(),
  ).contains(start.wall);

  Iterable<IcalDate> starts(
    IcalDate start,
    DateTime from,
    DateTime to, {
    ExpansionBudget? budget,
  }) sync* {
    final work = budget ?? ExpansionBudget();
    final offsets = start.allDay
        ? <Duration>[]
        : start.zone.zones.map((zone) => zone.offset);
    var minOffset = Duration.zero;
    var maxOffset = Duration.zero;
    if (offsets.isNotEmpty) {
      minOffset = offsets.reduce((a, b) => a < b ? a : b);
      maxOffset = offsets.reduce((a, b) => a > b ? a : b);
    }
    var upper = to.toUtc().add(maxOffset);
    if (_cutoff case final cutoff?) {
      final end = _absoluteUntil ? cutoff.wall.add(maxOffset) : cutoff.wall;
      if (end.isBefore(upper)) upper = end.add(_second);
    }
    if (!upper.isAfter(start.wall) || count == 1) return;
    final requested = from.toUtc().add(minOffset);
    final directCount =
        count != null &&
        _parts.isEmpty &&
        byWeekDays.isEmpty &&
        frequency.index <= Frequency.daily.index;
    final lower =
        (count == null || directCount) && requested.isAfter(start.wall)
        ? requested
        : start.wall;
    final step = directCount ? _stepSeconds * actualInterval : 1;
    final elapsed = lower.difference(start.wall).inSeconds;
    var accepted = directCount ? (elapsed + step - 1) ~/ step : 1;
    if (accepted < 1) accepted = 1;
    if (count != null && accepted >= count!) return;
    for (final wall in _walls(start.wall, lower, upper, work)) {
      if (!wall.isAfter(start.wall)) continue;
      final candidate = start.at(wall);
      final instant = candidate.instant()!;
      if (_absoluteUntil && until!.isBefore(instant)) continue;
      accepted++;
      if (!instant.isBefore(from) && instant.isBefore(to)) yield candidate;
      if (accepted == count) break;
    }
    if (budget == null && work.truncated) {
      throw const FormatException('Recurrence work budget exceeded');
    }
  }

  static const _second = Duration(seconds: 1);
  static const _day = Duration(days: 1);

  DateTime _yearStart(int year) => hasByWeeks
      ? weekOf(DateTime.utc(year, 1, 4), weekStart)
      : DateTime.utc(year);

  int _weekYear(DateTime date) {
    if (date.isBefore(_yearStart(date.year))) return date.year - 1;
    if (!date.isBefore(_yearStart(date.year + 1))) return date.year + 1;
    return date.year;
  }

  int get _stepSeconds => switch (frequency) {
    Frequency.secondly => 1,
    Frequency.minutely => 60,
    Frequency.hourly => 3600,
    Frequency.daily => 86400,
    Frequency.weekly => 604800,
    _ => 0,
  };

  Iterable<DateTime> _walls(
    DateTime start,
    DateTime lower,
    DateTime upper,
    ExpansionBudget budget,
  ) sync* {
    if (!lower.isBefore(upper)) return;
    final anchor = switch (frequency) {
      Frequency.yearly => _yearStart(_weekYear(start)),
      Frequency.monthly => DateTime.utc(start.year, start.month),
      Frequency.weekly => weekOf(start, weekStart),
      Frequency.daily => dayOf(start),
      Frequency.hourly => DateTime.utc(
        start.year,
        start.month,
        start.day,
        start.hour,
      ),
      Frequency.minutely => start.subtract(Duration(seconds: start.second)),
      Frequency.secondly => start,
    };
    final monthAnchor = anchor.year * 12 + anchor.month - 1;
    final yearAnchor = _weekYear(start);
    final distance = switch (frequency) {
      Frequency.yearly => _weekYear(lower) - yearAnchor,
      Frequency.monthly => lower.year * 12 + lower.month - 1 - monthAnchor,
      _ => lower.difference(anchor).inSeconds ~/ _stepSeconds,
    };
    final limit = switch (frequency) {
      Frequency.yearly => _weekYear(upper) - yearAnchor,
      Frequency.monthly => upper.year * 12 + upper.month - 1 - monthAnchor,
      _ => upper.difference(anchor).inSeconds ~/ _stepSeconds,
    };
    for (
      var offset = distance ~/ actualInterval * actualInterval;
      offset <= limit && budget.take();
      offset += actualInterval
    ) {
      final period = switch (frequency) {
        Frequency.yearly => _yearStart(yearAnchor + offset),
        Frequency.monthly => DateTime.utc(anchor.year, anchor.month + offset),
        _ => anchor.add(Duration(seconds: offset * _stepSeconds)),
      };
      if (!period.isBefore(upper)) return;
      final expanded = frequency.index >= Frequency.daily.index;
      final end = switch (frequency) {
        Frequency.yearly => _yearStart(yearAnchor + offset + 1),
        Frequency.monthly => DateTime.utc(period.year, period.month + 1),
        Frequency.weekly => period.add(const Duration(days: 7)),
        _ => dayOf(period).add(_day),
      };
      final positions = _parts['BYSETPOS'];
      final days = <DateTime>[];
      var day = dayOf(period);
      if (positions == null && day.isBefore(dayOf(lower))) day = dayOf(lower);
      while (day.isBefore(end) && (positions != null || day.isBefore(upper))) {
        if (expanded && !budget.take()) return;
        final months = _parts['BYMONTH'];
        if (frequency == Frequency.yearly &&
            months != null &&
            !months.contains(day.month)) {
          day = DateTime.utc(day.year, day.month + 1);
          continue;
        }
        if (_matchesDay(day, start, yearAnchor + offset)) days.add(day);
        day = day.add(_day);
      }
      if (days.isEmpty) continue;
      final hours = _times('BYHOUR', Frequency.daily, start.hour, period.hour);
      final minutes = _times(
        'BYMINUTE',
        Frequency.hourly,
        start.minute,
        period.minute,
      );
      final seconds = _times(
        'BYSECOND',
        Frequency.minutely,
        start.second,
        period.second,
      );
      final perHour = minutes.length * seconds.length;
      final perDay = hours.length * perHour;
      if (perDay == 0) continue;
      final size = days.length * perDay;
      final selected = positions == null
          ? null
          : (<int>{
              for (final position in positions)
                if (position.abs() <= size)
                  position < 0 ? size + position : position - 1,
            }.toList()..sort());
      for (var index = 0; index < (selected?.length ?? size); index++) {
        if (!budget.take()) return;
        final i = selected?[index] ?? index;
        final day = days[i ~/ perDay];
        final candidate = DateTime.utc(
          day.year,
          day.month,
          day.day,
          hours[i % perDay ~/ perHour],
          minutes[i % perHour ~/ seconds.length],
          seconds[i % seconds.length],
        );
        if (!candidate.isBefore(lower) && candidate.isBefore(upper)) {
          yield candidate;
        }
      }
    }
  }

  List<int> _times(String key, Frequency expandAt, int initial, int current) {
    final listed = _parts[key];
    if (frequency.index >= expandAt.index) return listed ?? [initial];
    return listed == null || listed.contains(current) ? [current] : const [];
  }

  bool _matchesDay(DateTime day, DateTime start, int year) {
    final monthSize = DateTime.utc(day.year, day.month + 1, 0).day;
    final yearDay = day.difference(DateTime.utc(day.year)).inDays + 1;
    final yearSize = DateTime.utc(day.year + 1)
        .difference(DateTime.utc(day.year))
        .inDays;
    if (!_includes('BYMONTH', day.month, 12) ||
        !_includes('BYMONTHDAY', day.day, monthSize) ||
        !_includes('BYYEARDAY', yearDay, yearSize)) {
      return false;
    }
    if (hasByWeeks) {
      final first = _yearStart(year);
      final size = _yearStart(year + 1).difference(first).inDays ~/ 7;
      if (!_includes('BYWEEKNO', day.difference(first).inDays ~/ 7 + 1, size)) {
        return false;
      }
    }
    if (byWeekDays.isNotEmpty) {
      final monthly = frequency == Frequency.monthly || hasByMonths;
      final position = monthly ? day.day : yearDay;
      final length = monthly ? monthSize : yearSize;
      return byWeekDays.any(
        (entry) =>
            entry.day == day.weekday &&
            (entry.ordinal == 0 ||
                entry.ordinal == (position - 1) ~/ 7 + 1 ||
                entry.ordinal == -((length - position) ~/ 7 + 1)),
      );
    }
    if (frequency == Frequency.weekly) return day.weekday == start.weekday;
    if (frequency == Frequency.monthly && !hasByMonthDays) {
      return day.day == start.day;
    }
    if (frequency == Frequency.yearly &&
        !hasByYearDays &&
        !hasByMonthDays &&
        !hasByWeeks) {
      return day.day == start.day && (hasByMonths || day.month == start.month);
    }
    return true;
  }

  bool _includes(String key, int position, int size) {
    final values = _parts[key];
    return values == null ||
        values.contains(position) ||
        values.contains(position - size - 1);
  }
}
