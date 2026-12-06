import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/core/medication_text.dart';
import 'package:easycalendar/core/reminder_history.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:easycalendar/mcp/medication_input.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/medication.dart';

void main() {
  setUpAll(() async {
    zones.initializeTimeZones();
    await initializeDateFormatting();
  });

  test('only the earliest configured time in each entry gets the alarm', () {
    final plan = isoprinosin(
      eveningReminderTime: defaultEveningReminderTime,
      skips: [DateTime.utc(2026, 12, 4)],
      packs: const [
        MedicationPack(7, 1, [1140, 420, 720]),
        MedicationPack(4, 1, [720, 1140], continuesPreviousPack: true),
        MedicationPack(4, 1, [390], weekdays: [1, 4]),
      ],
    );
    final change = medicationChange(plan);
    final events = EventIndex(
      CalendarSnapshot([medicationCalendar], medicationResources(change)),
      plan.zone,
    ).between(DateTime.utc(2026, 12, 2), DateTime.utc(2027, 1, 30));
    final packs = <int>{};
    for (final event in events) {
      final node = event.source!.component;
      final pack = MedicationDetail.read(node)?.pack;
      final time = wallIn(event.start, plan.zone).hour;
      final marked = node.components('VALARM').where(isEveningAlarm).toList();
      final expected = switch ((pack, time)) {
        (0, 7) => '-PT9H30M',
        (1, 12) => '-PT14H30M',
        (2, 6) => '-PT9H',
        _ => null,
      };
      expect(marked.map((alarm) => alarm.property('TRIGGER')!.rawValue), [
        ?expected,
      ]);
      if (expected != null) packs.add(pack!);
      if (pack != null) {
        expect(
          dayOf(wallIn(event.start, plan.zone)),
          isNot(DateTime.utc(2026, 12, 4)),
        );
      }
    }
    expect(packs, {0, 1, 2});
  });

  test('clock changes use elapsed duration and midnight uses PT24H', () {
    final zone = tz.getLocation('Europe/Prague');
    final plan = MedicationPlan(
      name: 'Imunor',
      unit: 'vial',
      start: DateTime.utc(2027, 3, 28, 6, 30),
      zone: zone,
      packs: const [
        MedicationPack(1, 1, [390]),
      ],
      doseAlarm: false,
      eveningReminderTime: defaultEveningReminderTime,
      callLead: null,
    );
    final snapshot = CalendarSnapshot([
      medicationCalendar,
    ], medicationResources(medicationChange(plan)));
    final alarm = scheduleReminders(
      snapshot,
      zone,
      from: DateTime.utc(2027, 3, 27),
      until: DateTime.utc(2027, 3, 29),
    ).single;
    expect(wallIn(alarm.trigger, zone), DateTime.utc(2027, 3, 27, 20, 30));
    expect(alarm.isEvening, isTrue);
    final midnight = const EventAlarm.before(
      Duration(days: 1),
      evening: true,
    ).component('Test');
    expect(midnight.property('TRIGGER')!.rawValue, '-PT24H');
  });

  test('legacy plan bytes and continuation flags round-trip', () {
    final utc = DateTime.utc(2026, 12, 3, 6, 30);
    MedicationState state({required bool continued, int? evening}) =>
        MedicationState(
          'legacy',
          3,
          MedicationPlan(
            name: 'Test',
            unit: 'tbl',
            start: utc,
            zone: tz.UTC,
            packs: [
              const MedicationPack(50, 2, [390]),
              MedicationPack(50, 1, [390], continuesPreviousPack: continued),
            ],
            eveningReminderTime: evening,
          ),
          null,
          null,
        );
    for (final version in [1, 2, 3]) {
      final plan = state(
        continued: version != 1,
        evening: version == 3 ? 0 : null,
      );
      final raw =
          '[$version,3,"Test","tbl",${utc.millisecondsSinceEpoch},"Etc/UTC",'
          '[[50,2,[390],[],""],[50,1,[390],[],""${version == 1 ? '' : ',true'}]],'
          '[],true,5,480,null,null,false,"","","",null,null,[]${version == 3 ? ',0' : ''}]';
      final encoded = base64Url.encode(utf8.encode(raw)).replaceAll('=', '');
      expect(plan.encode(), encoded);
      final event = IcalComponent.create('VEVENT', [
        IcalProperty.value(medicationIdProperty, 'legacy'),
        IcalProperty.value(medicationPlanProperty, encoded),
      ]);
      final decoded = MedicationState.read(event)!;
      expect(decoded.plan.eveningReminderTime, plan.plan.eveningReminderTime);
      expect(decoded.plan.hasDoseChanges, plan.plan.hasDoseChanges);
      expect(decoded.encode(), encoded);
    }
    for (final invalid in [-1, 1440]) {
      expect(
        () => scheduleMedication(state(continued: true, evening: invalid).plan),
        throwsA(MedicationProblem.eveningReminder),
      );
    }
  });

  test(
    'both alarms keep distinct keys and only the dose stays due after end',
    () {
      final plan = isoprinosin(
        contacts: true,
        eveningReminderTime: 0,
        callLead: null,
        packs: const [
          MedicationPack(1, 1, [1140], notes: 'Nalačno'),
        ],
      );
      final snapshot = CalendarSnapshot([
        medicationCalendar,
      ], medicationResources(medicationChange(plan)));
      final zone = plan.zone;
      final start = DateTime.utc(2026, 12, 2, 18);
      final alarms = scheduleReminders(
        snapshot,
        zone,
        from: reminderSearchStart(start, {}),
        until: start.add(reminderTick),
      );
      final [evening, dose] = alarms;
      expect(evening.isEvening, isTrue);
      expect(evening.isDose, isFalse);
      expect(dose.isDose, isTrue);
      expect(evening.key, isNot(dose.key));
      expect(evening.trigger, DateTime.utc(2026, 11, 30, 23));
      final marks = <String, ReminderMark>{};
      List<Reminder> due(DateTime now, {Set<String> visible = const {}}) =>
          dueReminders(
            alarms,
            marks,
            zone: zone,
            now: now,
            checkedAt: null,
            visible: visible,
          );
      final before = start.subtract(reminderTick);
      expect(due(before), [evening]);
      expect(due(start), [dose]);
      marks[evening.key] = ReminderMark(
        ReminderDisposition.snoozed,
        until: start.subtract(reminderTick ~/ 2),
      );
      expect(due(before), isEmpty);
      expect(due(start.subtract(reminderTick ~/ 2)), [evening]);
      expect(due(dose.event.end, visible: {evening.key}), [dose]);
      marks[evening.key] = ReminderMark.dismissed;
      expect(due(before), isEmpty);
      for (final (language, title, tomorrow, today) in [
        ('cs', 'Připomenutí léku', 'zítra 19:00', 'dnes 19:00'),
        ('en', 'Medicine reminder', 'tomorrow 19:00', 'today 19:00'),
      ]) {
        final text = reminderText(
          evening,
          now: evening.trigger,
          zone: zone,
          language: language,
        );
        expect(text.title, title);
        expect(text.lines, [
          'Isoprinosin 1 tbl (Anička)',
          tomorrow,
          contains('ends'),
          'Nalačno',
        ]);
        expect(
          reminderText(
            evening,
            now: start,
            zone: zone,
            language: language,
          ).lines[1],
          today,
        );
      }
    },
  );

  test('the heads-up gives way to the reminder of its own dose', () {
    for (final doseAlarm in [true, false]) {
      final plan = isoprinosin(
        eveningReminderTime: defaultEveningReminderTime,
        doseAlarm: doseAlarm,
        callLead: null,
        packs: const [
          MedicationPack(1, 1, [1140]),
        ],
      );
      final start = DateTime.utc(2026, 12, 2, 18);
      final alarms = scheduleReminders(
        CalendarSnapshot([
          medicationCalendar,
        ], medicationResources(medicationChange(plan))),
        plan.zone,
        from: reminderSearchStart(start, {}),
        until: start.add(reminderTick),
      );
      List<Reminder> due(DateTime now) => dueReminders(
        alarms,
        {},
        zone: plan.zone,
        now: now,
        checkedAt: null,
        visible: {},
      );
      expect(due(start.subtract(reminderTick)).map((a) => a.isEvening), [true]);
      expect(due(start).map((alarm) => alarm.isEvening), [!doseAlarm]);
    }
  });

  test(
    'without its marker an alarm on a dose is an ordinary dose reminder',
    () {
      final plan = isoprinosin(
        eveningReminderTime: defaultEveningReminderTime,
        callLead: null,
        packs: const [
          MedicationPack(1, 1, [1140]),
        ],
      );
      final start = DateTime.utc(2026, 12, 2, 18);
      final resources = medicationResources(medicationChange(plan));
      List<Reminder> alarms(List<CalendarResource> resources) =>
          scheduleReminders(
            CalendarSnapshot([medicationCalendar], resources),
            plan.zone,
            from: reminderSearchStart(start, {}),
            until: start.add(reminderTick),
          );
      final stripped = [
        for (final resource in resources)
          CalendarResource(
            calendar: resource.calendar,
            href: resource.href,
            etag: resource.etag,
            raw: resource.raw.replaceAll(
              '$medicationEveningProperty:TRUE\r\n',
              '',
            ),
          ),
      ];
      expect(
        stripped.map((resource) => resource.raw),
        isNot(resources.map((r) => r.raw)),
      );
      final marked = alarms(resources);
      final unmarked = alarms(stripped);
      expect(marked.map((alarm) => alarm.isEvening), [true, false]);
      expect(unmarked.map((alarm) => alarm.isEvening), [false, false]);
      expect(unmarked.map((alarm) => alarm.isDose), [true, true]);
    },
  );

  test(
    'MCP evening input defaults, validation, summary and save round trip',
    () {
      final base = medicationPlanJson(isoprinosin(), medicationCalendar.href);
      final without = {...base}..remove('eveningReminder');
      final absent = medicationPlanInput(without, tz.UTC);
      expect(absent.eveningReminderTime, isNull);
      expect(base['eveningReminder'], {'enabled': false, 'time': '21:30'});
      final plan = medicationPlanInput({
        ...without,
        'eveningReminder': {},
      }, tz.UTC);
      expect(plan.eveningReminderTime, defaultEveningReminderTime);
      final custom = medicationPlanInput({
        ...without,
        'eveningReminder': {'time': '00:01'},
        'doseReminder': false,
      }, tz.UTC);
      expect(custom.eveningReminderTime, 1);
      expect(custom.doseAlarm, isFalse);
      final input = medicationPlanJson(custom, medicationCalendar.href);
      expect(input['eveningReminder'], {'enabled': true, 'time': '00:01'});
      expect(
        medicationPlanJson(
          medicationPlanInput(input, tz.UTC),
          medicationCalendar.href,
        ),
        input,
      );
      expect(
        () => medicationPlanInput({
          ...without,
          'eveningReminder': {'time': '24:00'},
        }, tz.UTC),
        throwsA(MedicationProblem.eveningReminder),
      );
      final schedule = scheduleMedication(plan);
      expect(
        MedicationText('cs', 'cs').summary(plan, schedule),
        contains('Připomínka večer předem v 21:30'),
      );
      expect(
        MedicationText('en', 'en_GB').summary(plan, schedule),
        contains('Reminder the evening before at 21:30'),
      );
    },
  );
}
