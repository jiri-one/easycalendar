import 'package:intl/date_symbol_data_local.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_preferences.dart';
import '../core/calendar_time.dart';
import '../core/medication_metadata.dart';
import '../core/medication_plan.dart';
import '../core/medication_text.dart';
import 'event_input.dart';

DateTime? medicationDoseAnchor(
  CalendarResource resource,
  String? recurrenceId,
) {
  final events = resource
      .parse()
      .calendars
      .expand((root) => root.components('VEVENT'))
      .toList();
  final master = events
      .where((event) => event.property('RECURRENCE-ID') == null)
      .singleOrNull;
  if (master == null || !isMedicationDose(master)) {
    throw MedicationDoseProblem.notDose;
  }
  final recurring =
      events.length > 1 ||
      master.property('RRULE') != null ||
      master.property('RDATE') != null;
  if (recurring != (recurrenceId != null)) {
    throw MedicationDoseProblem.recurrenceId;
  }
  return recurrenceId == null ? null : recurrenceAnchor(recurrenceId);
}

Future<MedicationText> medicationTextFor(
  CalendarPreferences preferences,
  Map<String, String> environment,
) async {
  await initializeDateFormatting();
  String locale(String category) =>
      [
        environment['LC_ALL'],
        environment[category],
        environment['LANG'],
      ].nonNulls.where((value) => value.isNotEmpty).firstOrNull ??
      'C';
  final language = switch (preferences.language) {
    CalendarLanguage.system => calendarMessageLanguage(locale('LC_MESSAGES'))!,
    final selected => selected.name,
  };
  final system = dateLocale(locale('LC_TIME'));
  return MedicationText(
    language,
    preferences.formats == CalendarFormats.system
        ? system ?? language
        : language,
  );
}

MedicationPlan medicationPlanInput(
  Json input,
  tz.Location local, {
  tz.Location? existingZone,
}) {
  final name = (input['name'] as String).trim();
  final preset = input['unitPreset'] as String?;
  final unit = input['unit'] as String?;
  if (preset != null && unit != null) throw MedicationProblem.nameOrUnit;
  final unitPreset = preset == null
      ? (unit == null ? MedicationUnit.tbl : null)
      : MedicationUnit.values.asNameMap()[preset] ??
            (throw MedicationProblem.nameOrUnit);
  final zoneName = input['timeZone'] as String?;
  final zone = zoneName == null
      ? existingZone ?? local
      : resolveCalendarZone(zoneName) ??
            invalid('Use an IANA time zone, such as Europe/Prague.');
  if (existingZone != null && zone.name != existingZone.name) {
    invalid('Keep the plan’s existing time zone when changing it.');
  }
  final start = _asMedicationDate(
    input['start'] as String,
    MedicationProblem.firstDose,
  );
  if (start.second != 0) throw MedicationProblem.firstDose;
  final packs = [
    for (final pack in input['packs'] as List)
      _pack((pack as Map).cast<String, Object?>()),
  ];
  if (packs.firstOrNull?.continuesPreviousPack == true) {
    throw MedicationProblem.firstPackContinuation;
  }
  final skips = (input['skips'] as List?)?.cast<String>() ?? const [];
  final call = (input['callReminder'] as Map?)?.cast<String, Object?>();
  final callEnabled = call?['enabled'] != false;
  final clock = call?['time'] as String?;
  final callTime =
      clock == null || !callEnabled && !_clockPattern.hasMatch(clock)
      ? 480
      : _minutes(clock, MedicationProblem.call);
  final evening = (input['eveningReminder'] as Map?)?.cast<String, Object?>();
  final eveningClock = evening?['time'] as String?;
  final eveningTime = evening == null || evening['enabled'] == false
      ? null
      : eveningClock == null
      ? defaultEveningReminderTime
      : _minutes(eveningClock, MedicationProblem.eveningReminder);
  return MedicationPlan(
    name: name,
    unit: unitPreset?.name ?? unit!,
    unitPreset: unitPreset,
    start: start,
    zone: zone,
    packs: packs,
    skips: {for (final day in skips) _skip(day)}.toList()..sort(),
    person: (input['person'] as String? ?? '').trim(),
    doctor: (input['doctor'] as String? ?? '').trim(),
    phone: (input['phone'] as String? ?? '').trim(),
    doseAlarm: input['doseReminder'] != false,
    eveningReminderTime: eveningTime,
    callLead: callEnabled ? ((call?['workingDays'] as int?) ?? 5) : null,
    callTime: callTime,
  );
}

MedicationPack _pack(Json input) {
  final days = (input['weekdays'] as List?)?.cast<int>();
  final times = (input['times'] as List).cast<String>();
  if (days?.isEmpty == true) throw MedicationProblem.times;
  return MedicationPack(
    input['units'] as num,
    input['unitsPerDose'] as num,
    [for (final time in times) _minutes(time, MedicationProblem.times)],
    weekdays: days == null ? const [] : (days.toList()..sort()),
    notes: (input['notes'] as String? ?? '').trim(),
    continuesPreviousPack: input['continuesPreviousPack'] as bool? ?? false,
  );
}

DateTime _skip(String day) {
  try {
    return parseDay(day);
  } on Exception {
    throw MedicationProblem.skips;
  }
}

final _clockPattern = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$');
int _minutes(String input, MedicationProblem problem) {
  final match = _clockPattern.firstMatch(input);
  if (match == null) throw problem;
  return int.parse(match[1]!) * 60 + int.parse(match[2]!);
}

DateTime _asMedicationDate(String input, MedicationProblem problem) {
  try {
    return parseWallTime(input, false);
  } on Exception {
    throw problem;
  }
}

final _absoluteMoment = RegExp(
  r'^(\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d)?)(?:\.(\d{1,6}))?Z$',
);

DateTime medicationCutoff(String? input, tz.Location zone, DateTime now) {
  if (input == null) return now.toUtc();
  if (_absoluteMoment.firstMatch(input) case final match?) {
    final wall = _asMedicationDate(match[1]!, MedicationProblem.cutoff);
    final fraction = (match[2] ?? '').padRight(6, '0');
    return wall.add(Duration(microseconds: int.parse(fraction)));
  }
  final wall = _asMedicationDate(input, MedicationProblem.cutoff);
  return IcalDate(wall, zone, allDay: false).instant(omitGap: true) ??
      (throw MedicationProblem.cutoff);
}

String _iso(DateTime wall) => wall.toIso8601String().substring(0, 19);
String? _isoOrNull(DateTime? wall) => wall == null ? null : _iso(wall);
String _clock(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

Json medicationPlanJson(MedicationPlan plan, Uri calendar) => {
  'calendar': calendar.toString(),
  'name': plan.name,
  'start': _iso(plan.start),
  'timeZone': plan.zone.name,
  if (plan.unitPreset case final preset?)
    'unitPreset': preset.name
  else
    'unit': plan.unit,
  'person': plan.person,
  'doctor': plan.doctor,
  'phone': plan.phone,
  'skips': plan.skips.map((day) => _iso(day).substring(0, 10)).toList(),
  'packs': [
    for (final pack in plan.packs)
      {
        'units': pack.units,
        'unitsPerDose': pack.perDose,
        'times': pack.times.map(_clock).toList(),
        if (pack.weekdays.isNotEmpty) 'weekdays': pack.weekdays,
        'notes': pack.notes,
        if (pack.continuesPreviousPack) 'continuesPreviousPack': true,
      },
  ],
  'doseReminder': plan.doseAlarm,
  'eveningReminder': {
    'enabled': plan.eveningReminderTime != null,
    'time': _clock(plan.eveningReminderTime ?? defaultEveningReminderTime),
  },
  'callReminder': {
    'enabled': plan.callLead != null,
    'workingDays': ?plan.callLead,
    'time': _clock(plan.callTime),
  },
};

Json medicationSummaryJson(
  MedicationPlan plan,
  MedicationSchedule schedule,
  MedicationText text, {
  ({int pack, int hundredths})? stock,
}) {
  final dosesByEntry = medicationDosesByPack(schedule);
  final packNumbers = plan.packNumbers;
  final grouped = plan.hasDoseChanges;
  return {
    'text': text.summary(plan, schedule),
    'packs': [
      for (final (entry, pack) in plan.packs.indexed)
        if (grouped || dosesByEntry.containsKey(entry))
          {
            'pack': packNumbers[entry] + 1,
            if (grouped) 'entry': entry + 1,
            if (grouped) 'continuesPreviousPack': pack.continuesPreviousPack,
            'firstDose': _isoOrNull(dosesByEntry[entry]?.first.at),
            'lastDose': _isoOrNull(dosesByEntry[entry]?.last.at),
            'doseCount': dosesByEntry[entry]?.length ?? 0,
            'unitsPerDose': pack.perDose,
            'unit': text.unitLabel(plan, pack.perDose),
          },
    ],
    'splitDoses': [
      for (final dose in schedule.doses)
        if (dose.fromNextPack(packNumbers) case final next when next > 0)
          {
            'at': _iso(dose.at),
            'pack': packNumbers[dose.pack] + 1,
            'units': dose.units,
            'fromNextPack': next,
          },
    ],
    'lastDose': _isoOrNull(schedule.last),
    'call': _isoOrNull(schedule.call),
    'remainder': schedule.remainder,
    'callBeforeCutoff': schedule.callBeforeCutoff,
    'callAdjusted': schedule.callAdjusted,
    'noFuture': schedule.doses.isEmpty,
    'stock': stock == null
        ? null
        : {
            'pack': stock.pack + 1,
            'remainingUnits': medicationQuantity(stock.hundredths),
          },
  };
}
