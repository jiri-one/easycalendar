import 'dart:convert';

import 'calendar_time.dart';
import 'icalendar.dart';
import 'medication_plan.dart';

const medicationCategory = 'Medication';
const medicationIdProperty = 'X-EASYCALENDAR-MEDICATION-ID';
const medicationPlanProperty = 'X-EASYCALENDAR-MEDICATION-PLAN';
const medicationDoseProperty = 'X-EASYCALENDAR-MEDICATION-DOSE';
const medicationWriteProperty = 'X-EASYCALENDAR-MEDICATION-WRITE-ID';
const medicationCallMarker = 'call';

String? medicationIdOf(IcalComponent event) =>
    event.property(medicationIdProperty)?.text;

class MedicationState {
  const MedicationState(
    this.id,
    this.revision,
    this.plan,
    this.last,
    this.call, {
    this.ended = false,
    this.calendar,
  });

  final String id;
  final int revision;
  final MedicationPlan plan;
  final DateTime? last;
  final DateTime? call;
  final bool ended;
  final Uri? calendar;

  String encode() => jsonEncode([
    1,
    revision,
    plan.name,
    plan.unit,
    _wall(plan.start),
    plan.zone.name,
    [
      for (final pack in plan.packs)
        [pack.units, pack.perDose, pack.times, pack.weekdays, pack.notes],
    ],
    plan.skips.map(_wall).toList(),
    plan.doseAlarm,
    plan.callLead,
    plan.callTime,
    _wall(last),
    _wall(call),
    ended,
    plan.person,
    plan.doctor,
    plan.phone,
    calendar?.toString(),
    plan.unitPreset?.name,
  ]);

  static MedicationState? read(IcalComponent event) {
    final id = medicationIdOf(event);
    final raw = event.property(medicationPlanProperty)?.text;
    if (id == null ||
        id.isEmpty ||
        raw == null ||
        raw.length > maxCalendarLine) {
      return null;
    }
    try {
      if (jsonDecode(raw)
          case [
            1,
            int revision,
            String name,
            String unit,
            int start,
            String zoneName,
            List<dynamic> packs,
            List<dynamic> skips,
            bool doseAlarm,
            int? callLead,
            int callTime,
            int? last,
            int? call,
            bool ended,
            String person,
            String doctor,
            String phone,
            String? calendar,
            String? unitPreset,
          ]
          when revision >= 1 &&
              packs.length <= medicationPackLimit &&
              skips.length <= 366) {
        final zone = resolveCalendarZone(zoneName);
        if (zone == null) return null;
        return MedicationState(
          id,
          revision,
          MedicationPlan(
            name: name,
            unit: unit,
            start: _decodeWall(start)!,
            zone: zone,
            packs: packs.map(_decodePack).toList(),
            skips: skips.map((day) => _decodeWall(day as int)!).toList(),
            doseAlarm: doseAlarm,
            callLead: callLead,
            callTime: callTime,
            unitPreset: MedicationUnit.values
                .where((kind) => kind.name == unitPreset)
                .firstOrNull,
            person: person,
            doctor: doctor,
            phone: phone,
          ),
          _decodeWall(last),
          _decodeWall(call),
          ended: ended,
          calendar: calendar == null ? null : Uri.tryParse(calendar),
        );
      }
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    } on TypeError {
      return null;
    }
    return null;
  }

  static MedicationPack _decodePack(Object? data) {
    if (data case [
      int units,
      int perDose,
      List<dynamic> times,
      List<dynamic> days,
      String notes,
    ]) {
      return MedicationPack(
        units,
        perDose,
        List<int>.from(times),
        weekdays: List<int>.from(days),
        notes: notes,
      );
    }
    throw const FormatException('Invalid medication pack');
  }
}

class MedicationDetail {
  const MedicationDetail(
    this.pack,
    this.units,
    this.unit,
    this.packEnd, {
    this.fromNext = 0,
  });

  final int pack;
  final int units;
  final String unit;
  final DateTime packEnd;
  final int fromNext;

  String encode() => jsonEncode([pack, units, unit, _wall(packEnd), fromNext]);

  static MedicationDetail? read(IcalComponent event) {
    final raw = event.property(medicationDoseProperty)?.text;
    if (raw == null || raw.length > 512) return null;
    try {
      if (jsonDecode(raw)
          case [int pack, int units, String unit, int end, int next]
          when pack >= 0 &&
              pack < medicationPackLimit &&
              units > 0 &&
              next >= 0 &&
              next < units &&
              (next == 0 || pack + 1 < medicationPackLimit)) {
        return MedicationDetail(
          pack,
          units,
          unit,
          _decodeWall(end)!,
          fromNext: next,
        );
      }
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
    return null;
  }
}

int? _wall(DateTime? date) => date?.millisecondsSinceEpoch;

DateTime? _decodeWall(int? value) {
  if (value == null) return null;
  final date = DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  if (date.year < 1 || date.year > 9999) {
    throw const FormatException('Invalid medication date');
  }
  return date;
}
