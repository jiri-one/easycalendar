import 'dart:math';

import 'package:timezone/timezone.dart' as tz;

import 'calendar_time.dart';

class MedicationPack {
  const MedicationPack(
    this.units,
    this.perDose,
    this.times, {
    this.weekdays = const [],
    this.notes = '',
    this.continuesPreviousPack = false,
  });

  final num units;
  final num perDose;
  final List<int> times;
  final List<int> weekdays;
  final String notes;
  final bool continuesPreviousPack;

  static const initial = MedicationPack(50, 1, [420, 720, 1140]);
}

const medicationPackLimit = 32;
const defaultEveningReminderTime = 21 * 60 + 30;

enum MedicationUnit {
  tbl,
  tablet,
  capsule,
  vial,
  ampoule,
  sachet,
  drop,
  millilitre,
}

class MedicationPlan {
  const MedicationPlan({
    required this.name,
    required this.unit,
    required this.start,
    required this.zone,
    required this.packs,
    this.unitPreset,
    this.person = '',
    this.doctor = '',
    this.phone = '',
    this.skips = const [],
    this.doseAlarm = true,
    this.eveningReminderTime,
    this.callLead = 5,
    this.callTime = 480,
  });

  final String name;
  final String unit;
  final MedicationUnit? unitPreset;
  final DateTime start;
  final tz.Location zone;
  final List<MedicationPack> packs;
  final String person;
  final String doctor;
  final String phone;
  final List<DateTime> skips;
  final bool doseAlarm;
  final int? eveningReminderTime;
  final int? callLead;
  final int callTime;

  bool get hasDoseChanges => packs.any((pack) => pack.continuesPreviousPack);

  ({bool atDose, Duration? evening}) doseAlarms(int entry, int time) {
    final evening = eveningReminderTime;
    final times = entry < packs.length ? packs[entry].times : const <int>[];
    return (
      atDose: doseAlarm,
      evening: evening != null && times.isNotEmpty && time == times.reduce(min)
          ? Duration(minutes: 1440 - evening + time)
          : null,
    );
  }

  List<int> get packNumbers =>
      medicationPackNumbers(packs.map((pack) => pack.continuesPreviousPack));

  DateTime? instant(DateTime wall) =>
      IcalDate(wall, zone, allDay: false).instant(omitGap: true);

  String forPerson(String title) => person.isEmpty ? title : '$title ($person)';

  String get callSubject => [
    forPerson(name),
    if (doctor.isNotEmpty) doctor,
    if (phone.isNotEmpty) phone,
  ].join(', ');
}

List<int> medicationPackNumbers(Iterable<bool> continuations) {
  var number = -1;
  return [
    for (final continues in continuations)
      if (continues) number else ++number,
  ];
}

enum MedicationProblem implements Exception {
  nameOrUnit,
  contact,
  firstDose,
  cutoff,
  stock,
  stockCapacity,
  pack,
  firstPackContinuation,
  times,
  skips,
  call,
  eveningReminder,
  consumed,
  split,
  noDose,
  tooLong,
  clockGap,
}

class MedicationDose {
  const MedicationDose(
    this.at,
    this.pack,
    this.units, {
    this.fromNext = 0,
    this.laterUnits = const [],
  });

  final DateTime at;
  final int pack;
  final num units;
  final num fromNext;
  final List<int> laterUnits;

  num fromNextPack(List<int> packNumbers) {
    if (fromNext == 0) return 0;
    if (laterUnits.isEmpty) {
      return packNumbers[pack] == packNumbers[pack + 1] ? 0 : fromNext;
    }
    return medicationQuantity(
      laterUnits.indexed.fold(
        0,
        (total, entry) => packNumbers[pack] == packNumbers[pack + 1 + entry.$1]
            ? total
            : total + entry.$2,
      ),
    );
  }
}

class MedicationUsage {
  const MedicationUsage({this.units = const {}, this.last});

  final Map<int, num> units;
  final DateTime? last;
}

class MedicationSchedule {
  const MedicationSchedule(
    this.doses,
    this.last,
    this.call,
    this.remainder, {
    required this.callBeforeCutoff,
    this.callAdjusted = false,
  });

  final List<MedicationDose> doses;
  final DateTime? last;
  final DateTime? call;
  final num remainder;
  final bool callBeforeCutoff;
  final bool callAdjusted;
}

MedicationSchedule scheduleMedication(
  MedicationPlan plan, {
  DateTime? cutoff,
  DateTime? now,
  MedicationUsage usage = const MedicationUsage(),
  bool ended = false,
}) {
  if (ended) {
    return MedicationSchedule(
      const [],
      usage.last,
      null,
      0,
      callBeforeCutoff: false,
    );
  }
  _validate(plan);
  validateMedicationUsage(plan, usage);

  final doses = <MedicationDose>[];
  final packNumbers = plan.packNumbers;
  final excluded = plan.skips.toSet();
  final remaining = [
    for (var index = 0; index < plan.packs.length; index++)
      medicationEntryBalance(plan, usage, index),
  ];
  var previous = usage.last;
  var remainder = 0;
  for (var index = 0; index < plan.packs.length; index++) {
    final pack = plan.packs[index];
    final times = pack.times.toList()..sort();
    while (remaining[index] > 0) {
      final fullDose = medicationHundredths(pack.perDose);
      final taken = min(fullDose, remaining[index]);
      remaining[index] -= taken;
      var units = taken;
      final laterUnits = <int>[];
      for (
        var next = index + 1;
        units < fullDose && next < remaining.length;
        next++
      ) {
        if (packNumbers[next] > packNumbers[index] + 1) break;
        final extra = min(fullDose - units, remaining[next]);
        remaining[next] -= extra;
        units += extra;
        laterUnits.add(extra);
      }
      if (units < fullDose) {
        if (packNumbers[index] != packNumbers.last) {
          throw MedicationProblem.split;
        }
        remainder = units;
      }
      final at = _nextDose(plan, pack, times, excluded, previous, cutoff);
      if (doses.length == 20000) throw MedicationProblem.tooLong;
      doses.add(
        MedicationDose(
          at,
          index,
          medicationQuantity(units),
          fromNext: medicationQuantity(units - taken),
          laterUnits: laterUnits.length > 1 && units > taken
              ? laterUnits
              : const [],
        ),
      );
      previous = at;
    }
  }
  if (previous == null) throw MedicationProblem.noDose;
  DateTime? call;
  var callAdjusted = false;
  final lead = plan.callLead;
  if (lead != null) {
    final day = lead == 0
        ? workingDayBefore(shiftDays(previous, 1), 1)
        : workingDayBefore(previous, lead);
    call = day.add(Duration(minutes: plan.callTime));
    final first = usage.last == null && doses.isNotEmpty
        ? doses.first.at
        : plan.start;
    final today = now == null ? null : wallIn(now, plan.zone);
    if (call.isBefore(first) || today != null && call.isBefore(today)) {
      final threshold = today != null && today.isAfter(first) ? today : first;
      var next = shiftDays(threshold, 1);
      while (next.weekday > DateTime.friday || isCzechPublicHoliday(next)) {
        next = shiftDays(next, 1);
      }
      call = next.add(Duration(minutes: plan.callTime));
      callAdjusted = true;
    }
  }
  final callInstant = call == null ? null : _instant(plan, call);
  return MedicationSchedule(
    doses,
    previous,
    call,
    medicationQuantity(remainder),
    callBeforeCutoff:
        callInstant != null && cutoff != null && callInstant.isBefore(cutoff),
    callAdjusted: callAdjusted,
  );
}

void _validate(MedicationPlan plan) {
  if (plan.name.trim().isEmpty ||
      plan.unit.trim().isEmpty ||
      plan.name.length > 200 ||
      plan.unit.length > 60) {
    throw MedicationProblem.nameOrUnit;
  }
  if (plan.person.length > 200 ||
      plan.doctor.length > 200 ||
      plan.phone.length > 100) {
    throw MedicationProblem.contact;
  }
  if (!_validYear(plan.start) || plan.instant(plan.start) == null) {
    throw MedicationProblem.firstDose;
  }
  if (plan.packs.isEmpty || plan.packs.length > medicationPackLimit) {
    throw MedicationProblem.pack;
  }
  if (plan.packs.first.continuesPreviousPack) {
    throw MedicationProblem.firstPackContinuation;
  }
  for (final pack in plan.packs) {
    if (!validMedicationQuantity(pack.units) ||
        !validMedicationQuantity(pack.perDose) ||
        pack.notes.length > 1000) {
      throw MedicationProblem.pack;
    }
    if (pack.times.isEmpty ||
        pack.times.length > 24 ||
        pack.times.toSet().length != pack.times.length ||
        pack.times.any((time) => time < 0 || time >= 1440) ||
        pack.weekdays.toSet().length != pack.weekdays.length ||
        pack.weekdays.any((day) => day < 1 || day > 7) ||
        pack.weekdays.isNotEmpty && pack.times.length != 1) {
      throw MedicationProblem.times;
    }
  }
  if (plan.skips.length > 366 || plan.skips.any((day) => !_validYear(day))) {
    throw MedicationProblem.skips;
  }
  if (plan.callLead != null &&
      (plan.callLead! < 0 ||
          plan.callLead! > 365 ||
          plan.callTime < 0 ||
          plan.callTime >= 1440)) {
    throw MedicationProblem.call;
  }
  if (plan.eveningReminderTime case final time? when time < 0 || time >= 1440) {
    throw MedicationProblem.eveningReminder;
  }
}

int medicationHundredths(num value) => (value * 100).round();

void validateMedicationUsage(MedicationPlan plan, MedicationUsage usage) {
  if (usage.units.entries.any(
    (item) =>
        item.key < 0 ||
        item.key >= plan.packs.length ||
        item.value > plan.packs[item.key].units,
  )) {
    throw MedicationProblem.consumed;
  }
}

int medicationEntryBalance(
  MedicationPlan plan,
  MedicationUsage usage,
  int index,
) =>
    medicationHundredths(plan.packs[index].units) -
    medicationHundredths(usage.units[index] ?? 0);

({int pack, int hundredths})? medicationStockAt(
  MedicationPlan plan,
  MedicationUsage usage,
) {
  final numbers = plan.packNumbers;
  for (final (index, pack) in numbers.indexed) {
    final available = medicationEntryBalance(plan, usage, index);
    if (available <= 0) continue;
    var balance = available;
    for (
      var next = index + 1;
      next < numbers.length && numbers[next] == pack;
      next++
    ) {
      balance += medicationEntryBalance(plan, usage, next);
    }
    return (pack: pack, hundredths: balance);
  }
  return null;
}

num medicationQuantity(int hundredths) =>
    hundredths % 100 == 0 ? hundredths ~/ 100 : hundredths / 100;

bool validMedicationQuantity(
  num value, {
  bool allowZero = false,
  num maximum = 10000,
}) =>
    value.isFinite &&
    value >= (allowZero ? 0 : 0.01) &&
    value <= maximum &&
    (value * 100 - medicationHundredths(value)).abs() < 0.0000001;

String medicationQuantityText(num value) =>
    medicationQuantity(medicationHundredths(value)).toString();

bool _validYear(DateTime value) => value.year >= 1 && value.year <= 9999;

DateTime _instant(MedicationPlan plan, DateTime wall) {
  if (!_validYear(wall)) throw MedicationProblem.tooLong;
  return plan.instant(wall) ?? (throw MedicationProblem.clockGap);
}

DateTime _nextDose(
  MedicationPlan plan,
  MedicationPack pack,
  List<int> times,
  Set<DateTime> excluded,
  DateTime? previous,
  DateTime? cutoff,
) {
  var day = dayOf(plan.start);
  final cutoffWall = cutoff == null ? null : wallIn(cutoff, plan.zone);
  if (cutoffWall != null) {
    final cutoffDay = dayOf(cutoffWall);
    if (cutoffDay.isAfter(day)) day = cutoffDay;
  }
  if (previous != null) {
    final previousDay = shiftDays(
      dayOf(previous),
      pack.weekdays.isEmpty ? 0 : 1,
    );
    if (previousDay.isAfter(day)) day = previousDay;
  }
  for (; _validYear(day); day = shiftDays(day, 1)) {
    if (excluded.contains(day) ||
        pack.weekdays.isNotEmpty && !pack.weekdays.contains(day.weekday)) {
      continue;
    }
    for (final time in times) {
      final at = day.add(Duration(minutes: time));
      if (at.isBefore(plan.start) ||
          cutoffWall != null && at.isBefore(cutoffWall) ||
          previous != null && !at.isAfter(previous)) {
        continue;
      }
      final instant = _instant(plan, at);
      if (cutoff == null || !instant.isBefore(cutoff)) {
        return at;
      }
    }
  }
  throw MedicationProblem.tooLong;
}

DateTime workingDayBefore(DateTime date, int count) {
  var day = dayOf(date);
  while (count > 0) {
    day = shiftDays(day, -1);
    if (day.weekday <= DateTime.friday && !isCzechPublicHoliday(day)) count--;
  }
  return day;
}

bool isCzechPublicHoliday(DateTime date) {
  if (const {
    101,
    501,
    508,
    705,
    706,
    928,
    1028,
    1117,
    1224,
    1225,
    1226,
  }.contains(date.month * 100 + date.day)) {
    return true;
  }
  if (date.month < 3 || date.month > 4) return false;
  final year = date.year;
  final golden = year % 19;
  final century = year ~/ 100;
  final withinCentury = year % 100;
  final correction = (century - (century + 8) ~/ 25 + 1) ~/ 3;
  final moon = (19 * golden + century - century ~/ 4 - correction + 15) % 30;
  final weekday =
      (32 +
          2 * (century % 4) +
          2 * (withinCentury ~/ 4) -
          moon -
          withinCentury % 4) %
      7;
  final offset = (golden + 11 * moon + 22 * weekday) ~/ 451;
  final march = moon + weekday - 7 * offset + 114;
  final easter = DateTime.utc(year, march ~/ 31, march % 31 + 1);
  return dayOf(date) == shiftDays(easter, -2) ||
      dayOf(date) == shiftDays(easter, 1);
}
