import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'calendar.dart';
import 'calendar_time.dart';
import 'event_edit.dart';
import 'event_index.dart';
import 'event_mutation.dart';
import 'icalendar.dart';
import 'medication_metadata.dart';
import 'medication_plan.dart';
import 'medication_text.dart';

class MedicationRecord {
  const MedicationRecord(this.resource, this.master, this.state, this.dose);

  final CalendarResource resource;
  final IcalComponent master;
  final MedicationState state;
  final MedicationDetail? dose;

  EventResource _eventResource(CalendarResource fresh, DateTime anchor) =>
      EventResource(
        fresh,
        EventSource(resource, master, master, anchor),
        state.plan.zone,
      );

  String? endAt(
    CalendarResource fresh,
    DateTime cutoff,
    DateTime now, {
    String? plan,
  }) {
    final fraction = cutoff.millisecond * 1000 + cutoff.microsecond;
    final boundary = fraction == 0
        ? cutoff
        : cutoff.add(
            Duration(microseconds: Duration.microsecondsPerSecond - fraction),
          );
    return _eventResource(fresh, boundary).endMedicationAt(now, plan: plan);
  }
}

class MedicationHistory {
  MedicationHistory._(this.records);

  final List<MedicationRecord> records;

  MedicationState get state => records.first.state;
  Uri get calendar =>
      records
          .where((record) => record.resource.calendar == state.calendar)
          .firstOrNull
          ?.resource
          .calendar ??
      records.first.resource.calendar;

  static final _idLine = RegExp(
    '^$medicationIdProperty[:;]',
    caseSensitive: false,
    multiLine: true,
  );

  static MedicationHistory? find(CalendarSnapshot snapshot, String id) {
    final records = <MedicationRecord>[];
    for (final resource in snapshot.resources) {
      final raw = resource.raw;
      if (!_idLine.hasMatch(raw)) continue;
      final document = IcalDocument.parse(raw);
      for (final root in document.calendars) {
        for (final event in root.components('VEVENT')) {
          if (event.property('RECURRENCE-ID') != null ||
              medicationIdOf(event) != id) {
            continue;
          }
          final state = MedicationState.read(event);
          final dose = MedicationDetail.read(event);
          if (!document.wellFormed ||
              state == null ||
              dose == null &&
                  event.property(medicationDoseProperty)?.text !=
                      medicationCallMarker) {
            throw const UnsupportedEventEdit();
          }
          records.add(MedicationRecord(resource, event, state, dose));
        }
      }
    }
    if (records.isEmpty) return null;
    records.sort((a, b) {
      final revision = b.state.revision.compareTo(a.state.revision);
      return revision != 0
          ? revision
          : a.resource.href.toString().compareTo(b.resource.href.toString());
    });
    final identities = <(Uri, String?)>{};
    final canonical = records.first.state;
    for (final record in records) {
      if (!identities.add((
            record.resource.calendar,
            record.master.property('UID')?.rawValue,
          )) ||
          record.state.revision == canonical.revision &&
              record.state.encode() != canonical.encode()) {
        throw const ResourceConflict();
      }
    }
    return MedicationHistory._(List.unmodifiable(records));
  }

  DateTime? _lastCutoff;
  MedicationUsage? _lastUsage;
  DateTime? _overviewAt;
  MedicationDoseOverview? _overview;

  late final _doses = records.where((record) => record.dose != null).toList();
  late final _details = {
    for (final item in _doses) item.resource.href: item.dose!,
  };
  late final _doseIndex = EventIndex(
    CalendarSnapshot([
      for (final href in _doses.map((item) => item.resource.calendar).toSet())
        CalendarInfo(href: href, name: ''),
    ], _doses.map((item) => item.resource).toList()),
    state.plan.zone,
  );

  Iterable<CalendarEvent> _dosesThrough(
    DateTime at, {
    bool includeRecorded = false,
  }) {
    final last = includeRecorded ? _latestTakenDose(at)?.start ?? at : at;
    final window = _doseIndex.window(
      DateTime.utc(1),
      shiftDays(wallIn(last, state.plan.zone), 1),
    );
    if (window.truncated) throw MedicationProblem.tooLong;
    return window.events.where(
      (event) =>
          !event.cancelled &&
          (!event.start.isAfter(at) || includeRecorded && event.doseTaken),
    );
  }

  MedicationDoseOverview doseOverview(
    DateTime at, {
    bool includeRecorded = true,
  }) {
    if (includeRecorded && _overviewAt == at) return _overview!;
    final packNumbers = state.plan.packNumbers;
    final counts = <int, ({int due, int taken})>{};
    final missing = <CalendarEvent>[];
    var omitted = 0;
    for (final event in _dosesThrough(
      at,
      includeRecorded: includeRecorded,
    ).toList().reversed) {
      final dose = _details[event.source!.resource.href]!;
      final pack = dose.pack < packNumbers.length
          ? packNumbers[dose.pack]
          : dose.physicalPack ?? dose.pack;
      final count = counts[pack] ?? (due: 0, taken: 0);
      final taken = event.doseTaken;
      counts[pack] = (due: count.due + 1, taken: count.taken + (taken ? 1 : 0));
      if (!taken) {
        if (missing.length < 10) {
          missing.add(event);
        } else {
          omitted++;
        }
      }
    }
    final overview = (
      packs: Map.fromEntries(
        counts.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
      ),
      missing: missing,
      more: omitted,
    );
    if (includeRecorded) {
      _overviewAt = at;
      _overview = overview;
    }
    return overview;
  }

  int get doseRecordCount => [
    for (final record in _doses)
      for (final node in record.resource.parse().calendars.single.components(
        'VEVENT',
      ))
        if (node.property(medicationTakenProperty) != null) node,
  ].length;

  ({String title, DateTime start})? _latestTakenDose(DateTime cutoff) {
    ({String title, DateTime start})? latest;
    for (final record in _doses) {
      if (!record.resource.raw.toUpperCase().contains(
        medicationTakenProperty,
      )) {
        continue;
      }
      final dose = record
          ._eventResource(record.resource, cutoff)
          .latestMedicationRecord(cutoff);
      if (dose != null &&
          (latest == null || dose.start.isAfter(latest.start))) {
        latest = dose;
      }
    }
    return latest;
  }

  void checkTakenCutoff(DateTime cutoff) {
    if (_latestTakenDose(cutoff) case final dose?) {
      throw TakenDoseAtCutoff(dose.title, wallIn(dose.start, state.plan.zone));
    }
  }

  MedicationUsage usageBefore(DateTime cutoff) {
    if (_lastCutoff == cutoff) return _lastUsage!;
    final zone = state.plan.zone;
    final used = <int, int>{};
    DateTime? last;
    void consume(int pack, int hundredths) => used.update(
      pack,
      (before) => before + hundredths,
      ifAbsent: () => hundredths,
    );
    for (final event in _dosesThrough(cutoff)) {
      if (!event.start.isBefore(cutoff)) continue;
      if (event.allDay) throw const UnsupportedEventEdit();
      final dose = _details[event.source!.resource.href]!;
      final next = medicationHundredths(dose.fromNext);
      consume(dose.pack, medicationHundredths(dose.units) - next);
      if (dose.laterUnits.isNotEmpty) {
        for (final (offset, units) in dose.laterUnits.indexed) {
          if (units > 0) consume(dose.pack + 1 + offset, units);
        }
      } else if (next > 0) {
        consume(dose.pack + 1, next);
      }
      final at = wallIn(event.start, zone);
      if (last == null || at.isAfter(last)) last = at;
    }
    for (final adjustment in state.stock) {
      if (!adjustment.at.isAfter(cutoff)) {
        consume(adjustment.pack, adjustment.hundredths);
      }
    }
    _lastCutoff = cutoff;
    return _lastUsage = MedicationUsage(
      units: used.map(
        (pack, hundredths) => MapEntry(pack, medicationQuantity(hundredths)),
      ),
      last: last,
    );
  }
}

typedef MedicationDoseOverview = ({
  Map<int, ({int due, int taken})> packs,
  List<CalendarEvent> missing,
  int more,
});

class MedicationChange {
  const MedicationChange({
    required this.calendar,
    required this.state,
    required this.drafts,
    this.history,
    this.cutoff,
    this.deleteWhole = false,
  });

  final Uri calendar;
  final MedicationState state;
  final List<EventDraft> drafts;
  final MedicationHistory? history;
  final DateTime? cutoff;
  final bool deleteWhole;

  factory MedicationChange.save(
    MedicationPlan plan,
    Uri calendar,
    MedicationPreview preview,
    MedicationText text, {
    required String id,
    MedicationHistory? history,
    DateTime? cutoff,
  }) {
    if (cutoff != null) history?.checkTakenCutoff(cutoff);
    final schedule = preview.schedule;
    final oldCall = history?.state.call;
    final oldCallRemains =
        oldCall != null &&
        cutoff != null &&
        plan.instant(oldCall)?.isBefore(cutoff) == true;
    final state = MedicationState(
      id,
      (history?.state.revision ?? 0) + 1,
      plan,
      schedule.last,
      schedule.callBeforeCutoff
          ? (oldCallRemains ? oldCall : null)
          : schedule.call,
      calendar: calendar,
      stock: [
        for (final item in history?.state.stock ?? const <MedicationStock>[])
          if (cutoff == null || !item.at.isAfter(cutoff)) item,
        ...preview.adjustments,
      ],
    );
    return MedicationChange(
      calendar: calendar,
      state: state,
      history: history,
      cutoff: cutoff,
      drafts: medicationDrafts(
        state,
        schedule,
        calendar,
        packNote: text.packEnd,
        doseChangeNote: (at, dose) => text.doseChange(plan, at, dose),
        splitNote: text.split,
        unitLabel: (count) => text.unitLabel(plan, count),
        callTitle: text.callTitle,
        supplyNote: text.supplyEnd,
        phoneNote: text.phoneNote,
      ),
    );
  }

  factory MedicationChange.end(
    MedicationHistory history,
    DateTime cutoff, {
    bool deleteWhole = false,
  }) {
    if (deleteWhole) {
      cutoff = DateTime.utc(1);
    } else {
      history.checkTakenCutoff(cutoff);
    }
    final old = history.state;
    return MedicationChange(
      calendar: history.calendar,
      state: MedicationState(
        old.id,
        old.revision + 1,
        old.plan,
        deleteWhole ? null : history.usageBefore(cutoff).last,
        null,
        ended: true,
        calendar: history.calendar,
        stock: old.stock.where((item) => !item.at.isAfter(cutoff)).toList(),
      ),
      drafts: const [],
      history: history,
      cutoff: cutoff,
      deleteWhole: deleteWhole,
    );
  }
}

typedef MedicationPreview = ({
  MedicationSchedule schedule,
  List<MedicationStock> adjustments,
  ({int pack, int hundredths})? stock,
});

MedicationPreview previewMedication(
  MedicationPlan plan, {
  required MedicationUsage usage,
  required DateTime now,
  DateTime? cutoff,
  num? remainingUnits,
}) {
  final adjustments = <MedicationStock>[];
  ({int pack, int hundredths})? stock;
  if (remainingUnits != null) {
    // The count replaces entry usage, which would hide history that no longer fits.
    validateMedicationUsage(plan, usage);
    stock = medicationStockAt(plan, usage);
    if (stock == null || cutoff == null) {
      throw MedicationProblem.stock;
    }
    final entries = [
      for (final (index, pack) in plan.packNumbers.indexed)
        if (pack == stock.pack) index,
    ];
    final grouped = entries.length > 1;
    final capacity = grouped
        ? entries.fold(
            0,
            (total, index) =>
                total + medicationHundredths(plan.packs[index].units),
          )
        : 1000000;
    if (!validMedicationQuantity(
      remainingUnits,
      allowZero: true,
      maximum: medicationQuantity(capacity),
    )) {
      throw grouped ? MedicationProblem.stockCapacity : MedicationProblem.stock;
    }
    var balance = medicationHundredths(remainingUnits);
    stock = (pack: stock.pack, hundredths: balance);
    final used = {...usage.units};
    for (final index in entries.reversed) {
      final units = medicationHundredths(plan.packs[index].units);
      final available = grouped ? min(units, balance) : balance;
      balance -= available;
      final delta = medicationEntryBalance(plan, usage, index) - available;
      if (delta == 0) continue;
      adjustments.add((at: cutoff, pack: index, hundredths: delta));
      used[index] = medicationQuantity(units - available);
    }
    usage = MedicationUsage(units: used, last: usage.last);
  }
  return (
    schedule: scheduleMedication(plan, cutoff: cutoff, now: now, usage: usage),
    adjustments: adjustments,
    stock: stock ?? medicationStockAt(plan, usage),
  );
}

String medicationSeriesUid(EventDraft draft) {
  final state = draft.medication!;
  final key = jsonEncode([
    state.id,
    state.revision,
    draft.dose?.pack,
    draft.dose?.units,
    draft.dose?.fromNext,
    draft.times.start.millisecondsSinceEpoch,
    draft.rule,
  ]);
  return 'medication-${sha256.convert(utf8.encode(key)).toString().substring(0, 32)}';
}

List<EventDraft> medicationDrafts(
  MedicationState state,
  MedicationSchedule schedule,
  Uri calendar, {
  required String Function(int, DateTime) packNote,
  required String Function(DateTime, num) doseChangeNote,
  required String Function(num, String) splitNote,
  required String Function(num) unitLabel,
  required String Function(String) callTitle,
  required String Function(DateTime) supplyNote,
  required String Function(String) phoneNote,
}) {
  final plan = state.plan;
  final grouped = plan.hasDoseChanges;
  final packNumbers = plan.packNumbers;
  final byEntry = medicationDosesByPack(schedule);
  final lastByPack = {
    for (final dose in schedule.doses) packNumbers[dose.pack]: dose.at,
  };
  final nextInPack = <int, int>{};
  int? previous;
  for (final entry in byEntry.keys) {
    if (previous != null && packNumbers[previous] == packNumbers[entry]) {
      nextInPack[previous] = entry;
    }
    previous = entry;
  }
  final lanes = <(int, int, int, num, num, String), List<MedicationDose>>{};
  for (final dose in schedule.doses) {
    final day = plan.packs[dose.pack].weekdays.isEmpty ? 0 : dose.at.weekday;
    final time = dose.at.hour * 60 + dose.at.minute;
    lanes
        .putIfAbsent((
          dose.pack,
          day,
          time,
          dose.units,
          dose.fromNext,
          dose.laterUnits.join(','),
        ), () => [])
        .add(dose);
  }

  final drafts = <EventDraft>[];
  for (final MapEntry(key: (_, day, time, _, _, _), value: lane)
      in lanes.entries) {
    final interval = day == 0 ? 1 : 7;
    final frequency = day == 0 ? 'DAILY' : 'WEEKLY';
    var first = 0;
    for (var index = 1; index <= lane.length; index++) {
      if (index < lane.length &&
          lane[index].at == lane[index - 1].at.add(Duration(days: interval))) {
        continue;
      }
      final dose = lane[first];
      final pack = plan.packs[dose.pack];
      final physicalPack = packNumbers[dose.pack];
      final end = lastByPack[physicalPack]!;
      final fromNextPack = dose.fromNextPack(packNumbers);
      final count = index - first;
      final unit = unitLabel(dose.units);
      drafts.add(
        EventDraft(
          calendar: calendar,
          times: _times(plan, dose.at, 30),
          title: plan.forPerson(
            '${plan.name} ${medicationQuantityText(dose.units)} $unit',
          ),
          notes: [
            if (nextInPack[dose.pack] case final next?)
              doseChangeNote(
                byEntry[next]!.first.at,
                byEntry[next]!.first.units,
              )
            else
              packNote(physicalPack + 1, end),
            if (fromNextPack > 0)
              splitNote(fromNextPack, unitLabel(fromNextPack)),
            if (pack.notes.isNotEmpty) pack.notes,
          ].join('\n'),
          rule: count == 1 ? null : 'FREQ=$frequency;COUNT=$count',
          alarms: [
            if (plan.doseAlarm) const EventAlarm.before(Duration.zero),
            if (plan.eveningReminderTime case final evening?
                when time == pack.times.reduce(min))
              EventAlarm.before(
                Duration(minutes: 1440 - evening + time),
                evening: true,
              ),
          ],
          kind: EventKind.medication,
          medication: state,
          dose: MedicationDetail(
            dose.pack,
            dose.units,
            unit,
            end,
            fromNext: dose.fromNext,
            physicalPack: grouped ? physicalPack : null,
            laterUnits: dose.laterUnits,
          ),
        ),
      );
      first = index;
    }
  }

  if (schedule.call case final call? when !schedule.callBeforeCutoff) {
    drafts.add(
      EventDraft(
        calendar: calendar,
        times: _times(plan, call, 15),
        title: callTitle(plan.callSubject),
        notes: [
          supplyNote(schedule.last!),
          if (plan.phone.isNotEmpty) phoneNote(plan.phone),
        ].join('\n'),
        alarms: const [EventAlarm.before(Duration.zero)],
        kind: EventKind.medication,
        medication: state,
      ),
    );
  }
  return drafts;
}

EventTimes _times(MedicationPlan plan, DateTime start, int minutes) {
  final end = start.add(Duration(minutes: minutes));
  if (end.year > 9999) throw MedicationProblem.tooLong;
  return EventTimes(start, end, allDay: false, tzid: plan.zone.name);
}
