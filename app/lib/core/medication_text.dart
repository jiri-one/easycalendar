import 'package:intl/intl.dart';

import 'medication_metadata.dart';
import 'medication_plan.dart';

class MedicationText {
  MedicationText(this.language, String dateLocale)
    : _date = DateFormat.yMd(dateLocale),
      _weekday = DateFormat('EEE', dateLocale),
      _clock = DateFormat.jm(dateLocale).pattern!.contains('a')
          ? DateFormat.jm(dateLocale)
          : DateFormat('HH:mm', dateLocale);

  final String language;
  final DateFormat _date;
  final DateFormat _weekday;
  final DateFormat _clock;
  bool get _czech => language == 'cs';

  String moment(DateTime at) =>
      '${_weekday.format(at)} ${_date.format(at)} ${_clock.format(at)}';

  String takenCutoff(TakenDoseAtCutoff error) {
    final dose = '${error.title} (${moment(error.wallTime)})';
    return _czech
        ? 'Dávka $dose je zaznamenaná jako vzatá. Zvolte pozdější začátek změny nebo nejdřív zrušte záznam.'
        : 'Dose $dose is recorded as taken. Choose a later start for the change or clear the record first.';
  }

  String takenMove(TakenDoseMove error) => _czech
      ? 'Dávku ${error.title} nelze přesunout na pozdější den. Nejdřív zrušte záznam.'
      : 'Dose ${error.title} cannot be moved to a later day. Clear the record first.';

  String doseProblem(MedicationDoseProblem error) => switch (error) {
    MedicationDoseProblem.notDose =>
      _czech
          ? 'Záznam lze změnit jen u plánované dávky léku.'
          : 'Only a scheduled medication dose can have a taken record.',
    MedicationDoseProblem.futureDay =>
      _czech
          ? 'Jako vzatou lze zaznamenat dnešní nebo dřívější dávku v časovém pásmu plánu.'
          : 'Only doses today or earlier in the plan’s time zone can be recorded as taken.',
    MedicationDoseProblem.recurrenceId =>
      _czech
          ? 'Zadejte recurrenceId u opakované dávky a vynechte ho u jednorázové dávky.'
          : 'Pass recurrenceId for a recurring dose and omit it for a single dose.',
  };

  String genericPlanGuard(String id) => _czech
      ? 'Pro plán $id použijte medication_plan_get, medication_plan_save nebo medication_plan_end. Pro záznam dávky použijte medication_dose_taken. Běžné nástroje mohou přesunout či smazat jednu dávku nebo smazat připomínku k zavolání.'
      : 'Use medication_plan_get, medication_plan_save or medication_plan_end for $id. Use medication_dose_taken to record a dose. Generic event tools can move or delete one dose, or delete the call reminder.';

  String unitLabel(MedicationPlan plan, num count) => switch (plan.unitPreset) {
    final preset? => unit(preset, count),
    null => plan.unit,
  };

  String unit(MedicationUnit preset, num count) {
    final (one, other) = switch (preset) {
      MedicationUnit.tbl => ('tbl', 'tbl'),
      MedicationUnit.tablet => ('tablet', 'tablets'),
      MedicationUnit.capsule => ('capsule', 'capsules'),
      MedicationUnit.vial => ('vial', 'vials'),
      MedicationUnit.ampoule => ('ampoule', 'ampoules'),
      MedicationUnit.sachet => ('sachet', 'sachets'),
      MedicationUnit.drop => ('drop', 'drops'),
      MedicationUnit.millilitre => ('ml', 'ml'),
    };
    if (!_czech) {
      return Intl.pluralLogic(count, locale: language, one: one, other: other);
    }
    final (singular, few, many, plural) = switch (preset) {
      MedicationUnit.tbl => ('tbl', 'tbl', 'tbl', 'tbl'),
      MedicationUnit.tablet => ('tableta', 'tablety', 'tablety', 'tablet'),
      MedicationUnit.capsule => ('kapsle', 'kapsle', 'kapsle', 'kapslí'),
      MedicationUnit.vial => ('lahvička', 'lahvičky', 'lahvičky', 'lahviček'),
      MedicationUnit.ampoule => ('ampule', 'ampule', 'ampule', 'ampulí'),
      MedicationUnit.sachet => ('sáček', 'sáčky', 'sáčku', 'sáčků'),
      MedicationUnit.drop => ('kapka', 'kapky', 'kapky', 'kapek'),
      MedicationUnit.millilitre => ('ml', 'ml', 'ml', 'ml'),
    };
    return Intl.pluralLogic(
      count,
      locale: language,
      one: singular,
      few: few,
      many: many,
      other: plural,
    );
  }

  String packEnd(int pack, DateTime at) => _czech
      ? '$pack. balení končí ${moment(at)}'
      : 'Pack $pack ends ${moment(at)}';

  String packLabel(int pack, {required bool doseChange}) => doseChange
      ? (_czech
            ? 'Změna dávkování v balení $pack'
            : 'Dose change in pack $pack')
      : (_czech ? '$pack. balení' : 'Pack $pack');

  String doseChange(MedicationPlan plan, DateTime at, num dose) {
    final amount = '${medicationQuantityText(dose)} ${unitLabel(plan, dose)}';
    return _czech
        ? 'Od ${moment(at)} $amount na dávku'
        : 'From ${moment(at)}, $amount per dose';
  }

  String split(num amount, String unit) {
    final quantity = medicationQuantityText(amount);
    return _czech
        ? 'Část dávky z dalšího balení • $quantity $unit'
        : 'This dose uses $quantity $unit from the next pack.';
  }

  String callTitle(String subject) => _czech
      ? 'Zavolat o další balení: $subject'
      : 'Call for the next pack: $subject';

  String supplyEnd(DateTime at) =>
      _czech ? 'Poslední dávka ${moment(at)}' : 'Last dose ${moment(at)}';

  String phoneNote(String phone) => _czech ? 'Telefon $phone' : 'Phone $phone';

  String summary(MedicationPlan plan, MedicationSchedule schedule) {
    final groups = medicationDosesByPack(schedule);
    final packNumbers = plan.packNumbers;
    return [
      plan.forPerson(plan.name),
      if (schedule.doses.isEmpty)
        _czech
            ? 'Od tohoto času nezbývají žádné dávky.'
            : 'No remaining doses from this time.',
      for (final MapEntry(key: pack, value: doses) in groups.entries)
        ..._packSummary(plan, pack, doses, packNumbers),
      if (schedule.remainder > 0) _remainder(plan, schedule),
      if (plan.eveningReminderTime case final time?) _eveningReminder(time),
      if (schedule.call case final call?)
        '${callTitle(plan.callSubject)} • ${moment(call)}'
      else if (plan.doctor.isNotEmpty || plan.phone.isNotEmpty)
        [plan.doctor, plan.phone].where((value) => value.isNotEmpty).join(', '),
      if (schedule.callBeforeCutoff)
        _czech
            ? 'Vypočtený čas zavolání je před změnou.'
            : 'The calculated call time falls before the change.',
      if (schedule.callAdjusted)
        _czech
            ? 'Zavolání je posunuto na další pracovní den, protože vypočtený termín byl příliš brzy.'
            : 'The call moved to the next working day because the calculated date was too early.',
    ].join('\n');
  }

  String _eveningReminder(int minutes) {
    final time = _clock.format(DateTime.utc(2000, 1, 1, 0, minutes));
    return _czech
        ? 'Připomínka večer předem v $time'
        : 'Reminder the evening before at $time';
  }

  String _remainder(MedicationPlan plan, MedicationSchedule schedule) {
    final amount = schedule.remainder;
    final label = _czech ? 'Poslední neúplná dávka' : 'Final partial dose';
    return '${moment(schedule.last!)} • $label • '
        '${medicationQuantityText(amount)} ${unitLabel(plan, amount)}';
  }

  Iterable<String> _packSummary(
    MedicationPlan plan,
    int pack,
    List<MedicationDose> doses,
    List<int> packNumbers,
  ) sync* {
    final entry = plan.packs[pack];
    final size = entry.perDose;
    final number = packNumbers[pack] + 1;
    final label = packLabel(number, doseChange: entry.continuesPreviousPack);
    final full = doses.where((dose) => dose.units == size).toList();
    if (full.isEmpty) {
      if (entry.continuesPreviousPack) yield label;
      return;
    }
    final first = moment(full.first.at);
    final range = full.length == 1 ? first : '$first – ${moment(full.last.at)}';
    final count = full.length;
    final quantity = '${medicationQuantityText(size)} ${unitLabel(plan, size)}';
    final countText = Intl.pluralLogic(
      count,
      locale: language,
      one: _czech ? '1 dávka' : '1 dose',
      few: '$count dávky',
      other: _czech ? '$count dávek' : '$count doses',
    );
    yield _czech
        ? '$label • $range • $countText • $quantity na dávku'
        : '$label • $range • $countText of $quantity';
    for (final dose in full) {
      final next = dose.fromNextPack(packNumbers);
      if (next > 0) {
        yield '${moment(dose.at)} • ${split(next, unitLabel(plan, next))}';
      }
    }
  }
}

Map<int, List<MedicationDose>> medicationDosesByPack(
  MedicationSchedule schedule,
) {
  final groups = <int, List<MedicationDose>>{};
  for (final dose in schedule.doses) {
    groups.putIfAbsent(dose.pack, () => []).add(dose);
  }
  return groups;
}

String medicationProblemMessage(String language, MedicationProblem problem) {
  final (czech, english) = switch (problem) {
    MedicationProblem.nameOrUnit => (
      'Zadejte název léku a jednotku.',
      'Enter a medicine name and a unit.',
    ),
    MedicationProblem.contact => (
      'Zkraťte jméno osoby, jméno lékaře nebo telefon.',
      'Shorten the person, doctor or phone field.',
    ),
    MedicationProblem.firstDose => (
      'Zadejte platné datum a čas první dávky.',
      'Enter a valid first dose date and time.',
    ),
    MedicationProblem.cutoff => (
      'Zadejte platné datum a čas změny.',
      'Enter a valid date and time for the change.',
    ),
    MedicationProblem.stock => (
      'Zadejte 0 až 10 000 zbývajících jednotek v balení s nejvýše dvěma desetinnými místy.',
      'Enter 0–10,000 remaining units in the pack with up to two decimals.',
    ),
    MedicationProblem.stockCapacity => (
      'Zadejte zbývající jednotky v celém balení od nuly do jeho celkové velikosti, s nejvýše dvěma desetinnými místy.',
      'Enter the remaining units in the whole pack, from zero to its full size, with up to two decimals.',
    ),
    MedicationProblem.pack => (
      'Zadejte 0,01 až 10 000 jednotek v balení a na dávku s nejvýše dvěma desetinnými místy. Poznámky mohou mít až 1 000 znaků.',
      'Enter 0.01–10,000 units per pack and per dose with up to two decimals. Pack notes can have up to 1,000 characters.',
    ),
    MedicationProblem.firstPackContinuation => (
      'První položka musí začínat nové balení.',
      'The first entry must start a new pack.',
    ),
    MedicationProblem.times => (
      'Zadejte různé časy dávek. Pro týdenní rozvrh vyberte alespoň jeden den a zadejte jeden čas.',
      'Enter distinct dose times. For a weekday schedule, pick at least one day and enter one time.',
    ),
    MedicationProblem.skips => (
      'Zadejte až 366 platných dat k vynechání, jedno na řádek.',
      'Enter up to 366 valid dates to skip, one per line.',
    ),
    MedicationProblem.call => (
      'Zadejte 0 až 365 pracovních dnů a platný čas zavolání.',
      'Enter 0–365 working days and a valid time to call.',
    ),
    MedicationProblem.eveningReminder => (
      'Zadejte platný čas večerní připomínky.',
      'Enter a valid evening reminder time.',
    ),
    MedicationProblem.consumed => (
      'Ponechte balení použitá před zvoleným časem a zadejte nejméně tolik jednotek, kolik už bylo spotřebováno.',
      'Keep the packs already used at the selected time and cover the units already taken.',
    ),
    MedicationProblem.split => (
      'V dalším balení není dost jednotek k doplnění dávky.',
      'The next pack does not have enough units to complete a split dose.',
    ),
    MedicationProblem.noDose => (
      'Jednotky nestačí ani na jednu dávku.',
      'There are not enough units for a single dose.',
    ),
    MedicationProblem.tooLong => (
      'Rozvrh je příliš dlouhý. Použijte méně balení nebo kratší období.',
      'The schedule is too long. Use fewer packs or a shorter time range.',
    ),
    MedicationProblem.clockGap => (
      'Některý čas v rozvrhu při změně času neexistuje. Zvolte jiný čas nebo datum vynechte.',
      'A scheduled time does not exist when the clocks change. Choose another time or skip that date.',
    ),
  };
  return language == 'cs' ? czech : english;
}
