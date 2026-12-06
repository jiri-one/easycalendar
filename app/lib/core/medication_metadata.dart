import 'dart:convert';

import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'icalendar.dart';
import 'medication_plan.dart';

const medicationCategory = 'Medication';
const medicationIdProperty = 'X-EASYCALENDAR-MEDICATION-ID';
const medicationPlanProperty = 'X-EASYCALENDAR-MEDICATION-PLAN';
const medicationDoseProperty = 'X-EASYCALENDAR-MEDICATION-DOSE';
const medicationWriteProperty = 'X-EASYCALENDAR-MEDICATION-WRITE-ID';
const medicationTakenProperty = 'X-EASYCALENDAR-MEDICATION-TAKEN';
const medicationEveningProperty = 'X-EASYCALENDAR-MEDICATION-EVENING-REMINDER';
const medicationCallMarker = 'call';
const doseTitlePrefix = '✓ ';

String plainDoseTitle(String title) => title.startsWith(doseTitlePrefix)
    ? title.substring(doseTitlePrefix.length)
    : title;

class TakenDoseMove implements Exception {
  const TakenDoseMove(this.title);

  final String title;
}

enum MedicationDoseProblem implements Exception {
  notDose,
  futureDay,
  recurrenceId,
}

class TakenDoseAtCutoff implements Exception {
  const TakenDoseAtCutoff(this.title, this.wallTime);

  final String title;
  final DateTime wallTime;
}

extension MedicationDoseEvent on CalendarEvent {
  bool get doseTaken => _doseRecord?.property(medicationTakenProperty) != null;

  DateTime? get doseTakenAt {
    final raw = _doseRecord?.property(medicationTakenProperty)?.rawValue;
    if (raw == null || !RegExp(r'^\d{8}T\d{6}Z$').hasMatch(raw)) return null;
    try {
      return IcalDate.parse(raw, tz.UTC).instant()?.toUtc();
    } on FormatException {
      return null;
    }
  }

  IcalComponent? get _doseRecord {
    final source = this.source;
    if (source == null ||
        !isMedicationDose(source.master) ||
        source.recurring && identical(source.master, source.component)) {
      return null;
    }
    return source.component;
  }
}

bool isMedicationDose(IcalComponent master) =>
    medicationIdOf(master)?.isNotEmpty == true &&
    MedicationDetail.read(master) != null;

bool isEveningAlarm(IcalComponent alarm) =>
    alarm.property(medicationEveningProperty)?.rawValue.toUpperCase() == 'TRUE';

bool isMedicationCategory(String value) =>
    const {'medication', 'lék'}.contains(value.trim().toLowerCase());

typedef MedicationStock = ({DateTime at, int pack, int hundredths});

String? medicationIdOf(IcalComponent event) =>
    event.property(medicationIdProperty)?.text;

String? medicationIdIn(CalendarResource resource) {
  if (!_medicationIdLine.hasMatch(resource.raw)) return null;
  for (final root in resource.parse().calendars) {
    for (final event in root.components('VEVENT')) {
      if (event.property('RECURRENCE-ID') != null) continue;
      if (medicationIdOf(event) case final id?) return id;
    }
  }
  return null;
}

final _medicationIdLine = RegExp(
  '^$medicationIdProperty[:;]',
  caseSensitive: false,
  multiLine: true,
);

String medicationRoleOf(IcalComponent event) =>
    event.property(medicationDoseProperty)?.text == medicationCallMarker
    ? 'call'
    : 'dose';

class MedicationState {
  const MedicationState(
    this.id,
    this.revision,
    this.plan,
    this.last,
    this.call, {
    this.ended = false,
    this.calendar,
    this.stock = const [],
  });

  final String id;
  final int revision;
  final MedicationPlan plan;
  final DateTime? last;
  final DateTime? call;
  final bool ended;
  final Uri? calendar;
  final List<MedicationStock> stock;

  String encode() => base64Url
      .encode(
        utf8.encode(
          jsonEncode([
            plan.eveningReminderTime != null
                ? 3
                : (plan.hasDoseChanges ? 2 : 1),
            revision,
            plan.name,
            plan.unit,
            _wall(plan.start),
            plan.zone.name,
            [
              for (final pack in plan.packs)
                [
                  pack.units,
                  pack.perDose,
                  pack.times,
                  pack.weekdays,
                  pack.notes,
                  if (pack.continuesPreviousPack) true,
                ],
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
            [
              for (final item in stock)
                [item.at.microsecondsSinceEpoch, item.pack, item.hundredths],
            ],
            ?plan.eveningReminderTime,
          ]),
        ),
      )
      .replaceAll('=', '');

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
      if (jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(raw))))
          case [
            int version,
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
            List<dynamic> stock,
            ...final extra,
          ]
          when revision >= 1 &&
              packs.isNotEmpty &&
              packs.length <= medicationPackLimit &&
              skips.length <= 366) {
        final evening = switch ((version, extra)) {
          (1 || 2, []) => null,
          (3, [int time]) when time >= 0 && time < 1440 => time,
          _ => throw const FormatException(
            'Invalid medication plan version or evening reminder',
          ),
        };
        final zone = resolveCalendarZone(zoneName);
        if (zone == null) return null;
        final entries = [for (final pack in packs) _decodePack(pack, version)];
        if (entries.first.continuesPreviousPack) return null;
        return MedicationState(
          id,
          revision,
          MedicationPlan(
            name: name,
            unit: unit,
            start: _decodeWall(start)!,
            zone: zone,
            packs: entries,
            skips: skips.map((day) => _decodeWall(day as int)!).toList(),
            doseAlarm: doseAlarm,
            eveningReminderTime: evening,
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
          stock: stock.map(_decodeStock).toList(),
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

  static MedicationPack _decodePack(Object? data, int version) {
    if (data
        case [
          num units,
          num perDose,
          List<dynamic> times,
          List<dynamic> days,
          String notes,
          ...final flag,
        ]
        when validMedicationQuantity(units) &&
            validMedicationQuantity(perDose) &&
            (flag.isEmpty ||
                version >= 2 && flag.length == 1 && flag.single is bool)) {
      return MedicationPack(
        units,
        perDose,
        List<int>.from(times),
        weekdays: List<int>.from(days),
        notes: notes,
        continuesPreviousPack: flag.isNotEmpty && flag.single == true,
      );
    }
    throw const FormatException('Invalid medication pack');
  }

  static MedicationStock _decodeStock(Object? data) {
    if (data case [int at, int pack, int hundredths]
        when pack >= 0 && pack < medicationPackLimit) {
      return (
        at: DateTime.fromMicrosecondsSinceEpoch(at, isUtc: true),
        pack: pack,
        hundredths: hundredths,
      );
    }
    throw const FormatException('Invalid medication stock adjustment');
  }
}

class MedicationDetail {
  const MedicationDetail(
    this.pack,
    this.units,
    this.unit,
    this.packEnd, {
    this.fromNext = 0,
    this.physicalPack,
    this.laterUnits = const [],
  });

  final int pack;
  final num units;
  final String unit;
  final DateTime packEnd;
  final num fromNext;
  final int? physicalPack;
  final List<int> laterUnits;

  String encode() => jsonEncode([
    pack,
    units,
    unit,
    _wall(packEnd),
    fromNext,
    if (physicalPack != null) physicalPack,
    if (laterUnits.isNotEmpty) laterUnits,
  ]);

  static MedicationDetail? read(IcalComponent event) {
    final raw = event.property(medicationDoseProperty)?.text;
    if (raw == null || raw.length > 1024) return null;
    try {
      if (jsonDecode(raw)
          case [
            int pack,
            num units,
            String unit,
            int end,
            num next,
            ...final extra,
          ]
          when pack >= 0 &&
              pack < medicationPackLimit &&
              validMedicationQuantity(units) &&
              validMedicationQuantity(next, allowZero: true) &&
              next < units &&
              (next == 0 || pack + 1 < medicationPackLimit)) {
        final (physicalPack, laterUnits) = switch (extra) {
          [] => (null, const <int>[]),
          [int physical] => (physical, const <int>[]),
          [int physical, List<dynamic> amounts] => (
            physical,
            List<int>.from(amounts),
          ),
          _ => throw const FormatException('Invalid medication dose'),
        };
        if (physicalPack != null && (physicalPack < 0 || physicalPack > pack) ||
            laterUnits.isNotEmpty &&
                (pack + laterUnits.length >= medicationPackLimit ||
                    laterUnits.any((amount) => amount < 0) ||
                    laterUnits.reduce((a, b) => a + b) !=
                        medicationHundredths(next))) {
          return null;
        }
        return MedicationDetail(
          pack,
          units,
          unit,
          _decodeWall(end)!,
          fromNext: next,
          physicalPack: physicalPack,
          laterUnits: laterUnits,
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
