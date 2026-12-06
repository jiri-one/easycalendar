import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/core/medication_text.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/medication.dart';

CalendarSnapshot snapshot(List<CalendarResource> resources) =>
    CalendarSnapshot([medicationCalendar], resources);

CalendarResource withRaw(CalendarResource resource, String raw) =>
    CalendarResource(
      calendar: resource.calendar,
      href: resource.href,
      etag: resource.etag,
      raw: raw,
    );

List<CalendarEvent> doses(List<CalendarResource> resources) =>
    EventIndex(snapshot(resources), tz.getLocation('Europe/Prague'))
        .window(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 29))
        .events
        .where((event) => isMedicationDose(event.source!.master))
        .toList();

EventResource resourceFor(CalendarEvent event) {
  final source = event.source!;
  return EventResource(
    source.resource,
    source,
    tz.getLocation('Europe/Prague'),
  );
}

CalendarResource record(
  CalendarEvent event,
  DateTime now, {
  bool taken = true,
}) => withRaw(
  event.source!.resource,
  resourceFor(event).setMedicationDoseTaken(taken, now),
);

void main() {
  setUpAll(zones.initializeTimeZones);
  setUpAll(initializeDateFormatting);

  test(
    'recurring record is an override and an unmark removes just that override',
    () {
      final first = doses(medicationResources(medicationChange(isoprinosin())))
          .first;
      final original = withRaw(
        first.source!.resource,
        first.source!.resource.raw.replaceFirst(
          'BEGIN:VEVENT',
          'BEGIN:VEVENT\r\n$medicationWriteProperty:fixture-token',
        ),
      );
      final seed = doses([original]).first;
      final marked = record(seed, medicationNow);
      final event = doses([marked]).first;
      expect(event.doseTaken, isTrue);
      expect(event.doseTakenAt, medicationNow);
      expect(event.title, '✓ Isoprinosin 2 tbl');
      final source = event.source!;
      expect(source.master.serialize(), seed.source!.master.serialize());
      expect(
        source.component.property(medicationTakenProperty)?.rawValue,
        '20261202T180000Z',
      );
      expect(
        source.component.property('RECURRENCE-ID')?.rawValue,
        '20261202T190000',
      );
      expect(source.component.property('RRULE'), isNull);
      expect(source.component.components('VALARM'), isEmpty);
      expect(source.component.property(medicationPlanProperty), isNull);
      expect(source.component.property(medicationWriteProperty), isNull);
      expect(
        record(event, medicationNow.add(const Duration(minutes: 5))).raw,
        marked.raw,
      );
      expect(record(event, medicationNow, taken: false).raw, original.raw);
    },
  );

  test('single dose retains unknown data and gets the planner alarm back', () {
    for (final alarm in [true, false]) {
      final original = medicationResources(
        medicationChange(
          isoprinosin(
            packs: const [
              MedicationPack(2, 2, [1140]),
            ],
            doseAlarm: alarm,
            callLead: null,
          ),
        ),
      ).single;
      final raw = original.raw.replaceFirst(
        'SUMMARY:Isoprinosin',
        'X-UNKNOWN;LANGUAGE=cs:value\r\nSUMMARY:✓ Isoprinosin',
      );
      final event = doses([withRaw(original, raw)]).single;
      expect(event.doseTaken, isFalse);
      final marked = doses([record(event, medicationNow)]).single;
      expect(marked.title, '✓ Isoprinosin 2 tbl');
      expect(marked.source!.component.components('VALARM'), isEmpty);
      expect(marked.source!.recurring, isFalse);
      final unmarked = doses([record(marked, medicationNow, taken: false)])
          .single;
      expect(unmarked.title, 'Isoprinosin 2 tbl');
      expect(unmarked.doseTaken, isFalse);
      expect(
        unmarked.source!.component.property('X-UNKNOWN')?.header,
        'X-UNKNOWN;LANGUAGE=cs',
      );
      expect(
        unmarked.source!.component
            .components('VALARM')
            .map((node) => node.property('TRIGGER')?.rawValue),
        alarm ? ['PT0S'] : [],
      );
    }
  });

  test('a moved occurrence keeps its time and custom data, with master alarms on unmark', () {
    final event = doses(
      medicationResources(
        medicationChange(
          isoprinosin(
            eveningReminderTime: defaultEveningReminderTime,
            packs: const [
              MedicationPack(50, 2, [1140]),
            ],
          ),
        ),
      ),
    ).first;
    final original = event.source!.resource;
    final before = EventDraft.forEvent(event, isoprinosin().zone);
    final after = before.withTimes(
      EventTimes(
        DateTime.utc(2026, 12, 2, 20),
        DateTime.utc(2026, 12, 2, 20, 30),
        allDay: false,
        tzid: 'Europe/Prague',
      ),
    );
    final moved = resourceFor(event)
        .mutate(EventPatch(before, after), EditScope.only, medicationNow)
        .original!;
    final movedEvent = doses([
      withRaw(
        original,
        moved.replaceFirst(
          'RECURRENCE-ID;',
          'X-THIRD-PARTY:value\r\nRECURRENCE-ID;',
        ),
      ),
    ]).first;
    final marked = doses([record(movedEvent, medicationNow)]).first;
    final cleared = doses([record(marked, medicationNow, taken: false)]).first;
    expect(marked.start, movedEvent.start);
    expect(cleared.start, movedEvent.start);
    expect(cleared.source!.anchor, event.source!.anchor);
    expect(cleared.source!.component.property('X-THIRD-PARTY')?.text, 'value');
    expect(
      cleared.source!.component
          .components('VALARM')
          .map((alarm) => alarm.serialize()),
      cleared.source!.master
          .components('VALARM')
          .map((alarm) => alarm.serialize()),
    );
    expect(
      cleared.source!.component.components('VALARM').where(isEveningAlarm),
      hasLength(1),
    );
  });

  for (final (count, doseAlarm) in [(1, true), (1, false), (2, true)]) {
    test(
      'taking and clearing a dose in a series of $count with doseAlarm=$doseAlarm',
      () {
        final plan = isoprinosin(
          eveningReminderTime: defaultEveningReminderTime,
          callLead: null,
          doseAlarm: doseAlarm,
          packs: [
            MedicationPack(count, 1, [1140]),
          ],
        );
        final start = DateTime.utc(2026, 12, 2, 18);
        List<Reminder> alarms(CalendarResource value) => scheduleReminders(
          snapshot([value]),
          plan.zone,
          from: DateTime.utc(2026, 12, 1),
          until: DateTime.utc(2026, 12, 3),
        ).where((alarm) => alarm.event.start.isAtSameMomentAs(start)).toList();
        final resource = medicationResources(medicationChange(plan)).single;
        final original = alarms(resource);
        expect(original.length, doseAlarm ? 2 : 1);
        expect(original.first.isEvening, isTrue);
        final taken = record(doses([resource]).first, start);
        expect(alarms(taken), isEmpty);
        final restored = record(doses([taken]).first, start, taken: false);
        expect(
          alarms(restored).map((alarm) => alarm.key),
          original.map((alarm) => alarm.key),
        );
      },
    );
  }

  test('only doses today or earlier in their own zone qualify', () {
    final plan = isoprinosin();
    final items = medicationResources(medicationChange(plan));
    final events = EventIndex(
      snapshot(items),
      tz.UTC,
    ).window(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 29)).events;
    final call = events.singleWhere(
      (event) => !isMedicationDose(event.source!.master),
    );
    final ordinary = withRaw(
      items.first,
      items.first.raw.replaceAll(medicationIdProperty, 'X-UNKNOWN-ID'),
    );
    final plain = EventIndex(snapshot([ordinary]), tz.UTC)
        .window(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 29))
        .events
        .first;
    for (final event in [call, plain]) {
      expect(
        () => record(event, medicationNow),
        throwsA(MedicationDoseProblem.notDose),
      );
    }
    final nextDayDose = doses(items)[1];
    expect(
      () => record(nextDayDose, medicationNow),
      throwsA(MedicationDoseProblem.futureDay),
    );
    expect(record(nextDayDose, DateTime.utc(2026, 12, 2, 23)), isNotNull);
  });

  test(
    'a recorded dose can move today or earlier and can be cleared tomorrow',
    () {
      final seed = doses(medicationResources(medicationChange(isoprinosin())))
          .first;
      final marked = doses([record(seed, medicationNow)]).first;
      EventPatch move(CalendarEvent event, Duration shift) {
        final draft = EventDraft.forEvent(event, isoprinosin().zone);
        final times = draft.times;
        return EventPatch(
          draft,
          draft.withTimes(
            EventTimes(
              times.start.add(shift),
              times.end.add(shift),
              allDay: false,
              tzid: times.tzid,
            ),
          ),
        );
      }

      final tomorrow = move(marked, const Duration(days: 1));
      expect(
        () =>
            resourceFor(marked).mutate(tomorrow, EditScope.only, medicationNow),
        throwsA(
          isA<TakenDoseMove>().having(
            (error) => error.title,
            'title',
            'Isoprinosin 2 tbl',
          ),
        ),
      );
      for (final shift in [
        const Duration(hours: 1),
        const Duration(days: -1),
      ]) {
        final raw = resourceFor(marked)
            .mutate(move(marked, shift), EditScope.only, medicationNow)
            .original!;
        expect(raw, contains('20261202T180000Z'));
      }
      final raw = resourceFor(marked)
          .mutate(
            tomorrow,
            EditScope.only,
            medicationNow.add(const Duration(days: 1)),
          )
          .original!;
      final moved = doses([withRaw(marked.source!.resource, raw)])
          .singleWhere((event) => event.doseTaken);
      final history = MedicationHistory.find(
        snapshot([moved.source!.resource]),
        medicationIdOf(moved.source!.master)!,
      )!;
      expect(history.doseOverview(medicationNow).packs, {
        0: (due: 1, taken: 1),
      });
      final cleared = doses([
        record(moved, medicationNow, taken: false),
      ]).singleWhere((event) => event.source!.anchor == marked.source!.anchor);
      expect(cleared.start, moved.start);
      expect(cleared.doseTaken, isFalse);
      expect(cleared.source!.component.components('VALARM'), hasLength(1));
    },
  );

  test(
    'reaffirming a record restores its title prefix and removes new alarms',
    () {
      final seed = doses(medicationResources(medicationChange(isoprinosin())))
          .first;
      final marked = record(seed, medicationNow);
      final raw = marked.raw
          .replaceFirst('SUMMARY:✓ Isoprinosin', 'SUMMARY:Updated Isoprinosin')
          .replaceFirst(
            'END:VEVENT\r\nEND:VCALENDAR',
            'BEGIN:VALARM\r\nTRIGGER:PT0S\r\nACTION:DISPLAY\r\nDESCRIPTION:Reminder\r\nEND:VALARM\r\nEND:VEVENT\r\nEND:VCALENDAR',
          );
      final changed = doses([withRaw(marked, raw)]).first;
      expect(changed.source!.component.components('VALARM'), hasLength(1));
      final saved = doses([
        record(changed, medicationNow.add(const Duration(minutes: 10))),
      ]).first;
      expect(saved.doseTakenAt, medicationNow);
      expect(saved.title, '✓ Updated Isoprinosin 2 tbl');
      expect(saved.source!.component.components('VALARM'), isEmpty);
    },
  );

  test(
    'cutoff reports the latest live record across series without its check',
    () {
      final change = medicationChange(isoprinosin());
      var items = medicationResources(change);
      final at = DateTime.utc(2026, 12, 3, 5);
      for (final hour in [7, 12, 19]) {
        final event = doses(items).firstWhere(
          (event) => event.start.day == 3 && event.start.hour == hour,
        );
        var marked = record(event, at);
        if (hour == 19) {
          marked = withRaw(
            marked,
            marked.raw.replaceFirst(
              'RECURRENCE-ID;',
              'STATUS:CANCELLED\r\nRECURRENCE-ID;',
            ),
          );
        }
        items = [
          for (final item in items) item.href == marked.href ? marked : item,
        ];
      }
      final history = MedicationHistory.find(snapshot(items), change.state.id)!;
      expect(history.doseRecordCount, 3);
      expect(
        () => MedicationChange.end(history, at),
        throwsA(
          isA<TakenDoseAtCutoff>()
              .having((error) => error.title, 'title', 'Isoprinosin 2 tbl')
              .having(
                (error) => error.wallTime,
                'time',
                DateTime.utc(2026, 12, 3, 12),
              ),
        ),
      );
      expect(
        MedicationChange.end(
          history,
          DateTime.utc(2026, 12, 3, 12),
        ).deleteWhole,
        isFalse,
      );
      for (final item in history.records) {
        item.endAt(item.resource, DateTime.utc(2026, 12, 3, 12), at);
      }
      expect(
        MedicationChange.end(history, at, deleteWhole: true).deleteWhole,
        isTrue,
      );
    },
  );

  test('early records count as due and empty packs have no overview row', () {
    final change = medicationChange(isoprinosin());
    final at = DateTime.utc(2026, 12, 2, 16);
    final items = medicationResources(change);
    final seed = doses(items).first;
    final mark = record(seed, at);
    final history = MedicationHistory.find(
      snapshot([
        for (final item in items) item.href == mark.href ? mark : item,
      ]),
      change.state.id,
    )!;
    expect(history.doseOverview(at).packs, {0: (due: 1, taken: 1)});
    expect(history.doseOverview(at, includeRecorded: false).packs, isEmpty);
    expect(history.doseOverview(at).missing, isEmpty);
  });

  test(
    'plan save and end keep earlier records and reject an inclusive cutoff',
    () {
      final plan = isoprinosin();
      final change = medicationChange(plan);
      final original = medicationResources(change);
      final event = doses(original).first;
      final marked = record(event, medicationNow);
      final resources = [
        for (final item in original) item.href == marked.href ? marked : item,
      ];
      final history = MedicationHistory.find(
        snapshot(resources),
        change.state.id,
      )!;
      final unmarked = MedicationHistory.find(
        snapshot(original),
        change.state.id,
      )!;
      final cutoff = event.start.add(const Duration(hours: 1));
      expect(
        history.usageBefore(cutoff).units,
        unmarked.usageBefore(cutoff).units,
      );
      final text = MedicationText('en', 'en');
      MedicationChange save(DateTime at) => MedicationChange.save(
        plan,
        medicationCalendar.href,
        previewMedication(
          plan,
          usage: history.usageBefore(at),
          now: medicationNow,
          cutoff: at,
        ),
        text,
        id: change.state.id,
        history: history,
        cutoff: at,
      );
      expect(() => save(event.start), throwsA(isA<TakenDoseAtCutoff>()));
      expect(
        () => MedicationChange.end(history, event.start),
        throwsA(isA<TakenDoseAtCutoff>()),
      );
      final saved = save(cutoff);
      final ended = MedicationChange.end(history, cutoff);
      for (final edit in [saved, ended]) {
        final revised = [
          for (final record in history.records)
            if (record.endAt(
                  record.resource,
                  edit.cutoff!,
                  medicationNow,
                  plan: edit.state.encode(),
                )
                case final raw?)
              withRaw(record.resource, raw),
        ];
        final entries = doses(revised);
        final kept = entries.single;
        expect(kept.doseTakenAt, medicationNow);
        final cleared = record(kept, medicationNow, taken: false);
        expect(
          cleared.parse().calendars.single.components('VEVENT'),
          hasLength(1),
        );
      }
    },
  );

  test('overview groups continuing entries, includes finished packs and caps misses', () {
    final plan = isoprinosin(
      packs: const [
        MedicationPack(50, 2, [420, 720, 1140]),
        MedicationPack(50, 1, [420, 720, 1140], continuesPreviousPack: true),
        MedicationPack(3, 1, [420, 720, 1140]),
      ],
    );
    final change = medicationChange(plan);
    final original = medicationResources(change);
    final now = DateTime.utc(2026, 12, 28, 8);
    final events = doses(original);
    final selected = [events.first, events[25]];
    final marks = {
      for (final event in selected)
        event.source!.resource.href: record(event, now),
    };
    final history = MedicationHistory.find(
      snapshot([for (final item in original) marks[item.href] ?? item]),
      change.state.id,
    )!;
    final results = history.doseOverview(now);
    expect(results.packs, {0: (due: 75, taken: 2), 1: (due: 2, taken: 0)});
    expect(results.missing, hasLength(10));
    expect(results.missing.first.start.toUtc(), DateTime.utc(2026, 12, 28, 6));
    expect(
      results.missing.first.start.isAfter(results.missing.last.start),
      isTrue,
    );
    expect(results.more, 65);
  });
}
