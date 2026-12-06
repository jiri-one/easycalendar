import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:timezone/timezone.dart' as tz;

final medicationCalendar = CalendarInfo(
  href: Uri.parse('https://fixture.invalid/medication/'),
  name: 'Kalendář',
  readOnly: false,
);
final medicationNow = DateTime.utc(2026, 12, 2, 18);

MedicationPlan isoprinosin({
  List<MedicationPack>? packs,
  List<DateTime> skips = const [],
  bool contacts = false,
  bool doseAlarm = true,
  int? eveningReminderTime,
  int? callLead = 5,
}) => MedicationPlan(
  name: 'Isoprinosin',
  unit: 'tbl',
  person: contacts ? 'Anička' : '',
  doctor: contacts ? 'MUDr. Nováková' : '',
  phone: contacts ? '603 123 456' : '',
  start: DateTime.utc(2026, 12, 2, 19),
  zone: tz.getLocation('Europe/Prague'),
  packs:
      packs ??
      const [
        MedicationPack(50, 2, [420, 720, 1140]),
        MedicationPack(50, 1, [420, 720, 1140]),
      ],
  skips: skips,
  doseAlarm: doseAlarm,
  eveningReminderTime: eveningReminderTime,
  callLead: callLead,
);

MedicationChange medicationChange(
  MedicationPlan plan, {
  MedicationHistory? history,
  Uri? calendar,
  DateTime? cutoff,
  bool ended = false,
  bool czech = false,
  String? id,
}) {
  final target = calendar ?? medicationCalendar.href;
  final schedule = scheduleMedication(
    plan,
    cutoff: cutoff,
    usage: history == null
        ? const MedicationUsage()
        : history.usageBefore(cutoff!),
    ended: ended,
  );
  final state = MedicationState(
    id ?? history?.state.id ?? 'medication-fixture',
    (history?.state.revision ?? 0) + 1,
    plan,
    schedule.last,
    schedule.call,
    ended: ended,
    calendar: target,
  );
  return MedicationChange(
    calendar: target,
    state: state,
    history: history,
    cutoff: cutoff,
    drafts: medicationDrafts(
      state,
      schedule,
      target,
      packNote: (pack, end) => czech
          ? '$pack. balení končí ${end.day}. ${end.month}. v ${end.hour}:00'
          : 'Pack $pack ends $end',
      doseChangeNote: (at, dose) => 'From $at, $dose ${plan.unit} per dose',
      splitNote: (units, unit) => '$units $unit from the next pack',
      unitLabel: (_) => plan.unit,
      callTitle: (subject) => 'Call for the next pack: $subject',
      supplyNote: (end) => 'Last dose $end',
      phoneNote: (phone) => 'Phone $phone',
    ),
  );
}

List<CalendarResource> medicationResources(MedicationChange change) => [
  for (final (i, draft) in change.drafts.indexed)
    CalendarResource(
      calendar: change.calendar,
      href: change.calendar.resolve('${change.state.id}-$i.ics'),
      etag: '"$i"',
      raw: newCalendarEvent(
        draft,
        '${change.state.id}-$i',
        medicationNow,
        change.state.plan.zone,
      ).serialize(),
    ),
];
