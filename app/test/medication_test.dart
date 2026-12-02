import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/l10n/app_localizations.dart';
import 'package:easycalendar/ui/medication_form.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/medication.dart';

void main() {
  setUpAll(zones.initializeTimeZones);

  test('dose and unit plurals use the selected language', () {
    final cs = lookupAppLocalizations(const Locale('cs'));
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      [
        for (final count in [1, 2, 5])
          medicationUnitLabel(cs, MedicationUnit.tablet, count),
      ],
      ['tableta', 'tablety', 'tablet'],
    );
    expect(
      [
        for (final count in [1, 2, 5])
          medicationUnitLabel(cs, MedicationUnit.vial, count),
      ],
      ['lahvička', 'lahvičky', 'lahviček'],
    );
    expect(
      [
        for (final count in [1, 2, 5])
          medicationUnitLabel(en, MedicationUnit.tablet, count),
      ],
      ['tablet', 'tablets', 'tablets'],
    );
    expect(
      [
        for (final count in [1, 2, 5])
          cs.medicationSummaryPack(1, 'datum', count, '3', 'tbl'),
      ],
      [
        '1. balení • datum • 1 dávka • 3 tbl na dávku',
        '1. balení • datum • 2 dávky • 3 tbl na dávku',
        '1. balení • datum • 5 dávek • 3 tbl na dávku',
      ],
    );
  });

  test('Isoprinosin follows the evening start and the mid-day end', () {
    final schedule = scheduleMedication(isoprinosin());
    expect(schedule.doses, hasLength(75));
    expect(schedule.doses.first.at, DateTime.utc(2026, 12, 2, 19));
    final first = schedule.doses.where((dose) => dose.pack == 0).toList();
    expect(first, hasLength(25));
    expect(first.every((dose) => dose.units == 2), isTrue);
    expect(first.last.at, DateTime.utc(2026, 12, 10, 19));
    expect(schedule.doses[25].at, DateTime.utc(2026, 12, 11, 7));
    expect(schedule.last, DateTime.utc(2026, 12, 27, 12));
    expect(schedule.call, DateTime.utc(2026, 12, 17, 8));
  });

  test('decimal pack quantities leave a scheduled final partial dose', () {
    final plan = isoprinosin(
      packs: const [
        MedicationPack(2.75, 0.5, [1140]),
      ],
      callLead: null,
    );
    final schedule = scheduleMedication(plan);
    expect(schedule.doses.map((dose) => dose.units), [
      0.5,
      0.5,
      0.5,
      0.5,
      0.5,
      0.25,
    ]);
    expect(schedule.remainder, 0.25);
    final drafts = medicationChange(plan).drafts;
    expect(drafts.map((draft) => draft.title), [
      'Isoprinosin 0.5 tbl',
      'Isoprinosin 0.25 tbl',
    ]);
    expect(drafts.last.rule, isNull);
    expect(
      drafts.map(medicationSeriesUid),
      medicationChange(plan).drafts.map(medicationSeriesUid),
    );
    final state = MedicationState.read(
      medicationResources(medicationChange(plan)).first
          .parse()
          .calendars
          .single
          .components('VEVENT')
          .single,
    )!;
    expect(state.plan.packs.single.units, 2.75);
  });

  test(
    'call lead zero uses the last working day and past calls shift forward',
    () {
      final plan = isoprinosin(
        packs: const [
          MedicationPack(5, 1, [1140]),
        ],
        callLead: 0,
      );
      final schedule = scheduleMedication(plan);
      expect(schedule.last, DateTime.utc(2026, 12, 6, 19));
      expect(schedule.call, DateTime.utc(2026, 12, 4, 8));
      final adjusted = scheduleMedication(
        plan,
        now: DateTime.utc(2026, 12, 4, 12),
      );
      expect(adjusted.call, DateTime.utc(2026, 12, 7, 8));
      expect(adjusted.callAdjusted, isTrue);
    },
  );

  test('a scheduled spring-forward gap explains the invalid time', () {
    final plan = MedicationPlan(
      name: 'Test',
      unit: 'ml',
      start: DateTime.utc(2026, 3, 28, 2, 30),
      zone: tz.getLocation('Europe/Prague'),
      packs: const [
        MedicationPack(2, 1, [150]),
      ],
    );
    expect(() => scheduleMedication(plan), throwsA(MedicationProblem.clockGap));
  });

  test('weekday packs start on the next matching day and cross years', () {
    final plan = MedicationPlan(
      name: 'Imunor',
      unit: 'lahvička',
      start: DateTime.utc(2026, 12, 3, 6, 30),
      zone: tz.getLocation('Europe/Prague'),
      packs: const [
        MedicationPack(4, 1, [390], weekdays: [1, 4]),
        MedicationPack(4, 1, [390], weekdays: [1]),
      ],
    );
    final schedule = scheduleMedication(plan);
    expect(schedule.doses.map((dose) => dose.at), [
      for (final day in [3, 7, 10, 14, 21, 28])
        DateTime.utc(2026, 12, day, 6, 30),
      DateTime.utc(2027, 1, 4, 6, 30),
      DateTime.utc(2027, 1, 11, 6, 30),
    ]);
    expect(schedule.call, DateTime.utc(2027, 1, 4, 8));
    expect(medicationChange(plan).drafts.map((draft) => draft.rule), [
      'FREQ=WEEKLY;COUNT=2',
      'FREQ=WEEKLY;COUNT=2',
      'FREQ=WEEKLY;COUNT=4',
      null,
    ]);
  });

  test(
    'a split dose keeps the old regimen and debit crosses into the next pack',
    () {
      final plan = isoprinosin(
        packs: const [
          MedicationPack(3, 2, [420, 720, 1140]),
          MedicationPack(5, 3, [720, 1140]),
        ],
        callLead: null,
      );
      final schedule = scheduleMedication(plan);
      expect(
        schedule.doses.map(
          (dose) => (dose.at, dose.pack, dose.units, dose.fromNext),
        ),
        [
          (DateTime.utc(2026, 12, 2, 19), 0, 2, 0),
          (DateTime.utc(2026, 12, 3, 7), 0, 2, 1),
          (DateTime.utc(2026, 12, 3, 12), 1, 3, 0),
          (DateTime.utc(2026, 12, 3, 19), 1, 1, 0),
        ],
      );
      expect(schedule.remainder, 1);
      expect(schedule.call, isNull);
      final change = medicationChange(plan);
      final history = MedicationHistory.find(
        CalendarSnapshot([medicationCalendar], medicationResources(change)),
        change.state.id,
      )!;
      final cutoff = plan.instant(DateTime.utc(2026, 12, 3, 12))!;
      final usage = history.usageBefore(cutoff);
      expect(usage.units, {0: 3, 1: 1});
      expect(
        scheduleMedication(plan, cutoff: cutoff, usage: usage).doses.first.at,
        DateTime.utc(2026, 12, 3, 12),
      );
    },
  );

  test('first dose snaps to a matching slot after skipped dates', () {
    final plan = isoprinosin(
      packs: const [
        MedicationPack(4, 1, [720]),
      ],
      skips: [DateTime.utc(2026, 12, 3)],
      callLead: 1,
    );
    final schedule = scheduleMedication(plan);
    expect(schedule.doses.map((dose) => dose.at), [
      for (final day in [4, 5, 6, 7]) DateTime.utc(2026, 12, day, 12),
    ]);
    expect(schedule.call, DateTime.utc(2026, 12, 7, 8));
    expect(schedule.callAdjusted, isTrue);
  });

  test(
    'a following weekday pack waits for another day even at a later time',
    () {
      final plan = isoprinosin(
        packs: const [
          MedicationPack(2, 1, [420]),
          MedicationPack(1, 1, [1140], weekdays: [DateTime.thursday]),
        ],
      );
      final schedule = scheduleMedication(plan);
      expect(schedule.last, DateTime.utc(2026, 12, 10, 19));
    },
  );

  test(
    'Czech holidays skip Easter and Christmas without counting the last day',
    () {
      for (final (month, day) in [
        (1, 1),
        (5, 1),
        (5, 8),
        (7, 5),
        (7, 6),
        (9, 28),
        (10, 28),
        (11, 17),
        (12, 24),
        (12, 25),
        (12, 26),
      ]) {
        expect(isCzechPublicHoliday(DateTime.utc(2026, month, day)), isTrue);
      }
      expect(isCzechPublicHoliday(DateTime.utc(2026, 4, 3)), isTrue);
      expect(isCzechPublicHoliday(DateTime.utc(2026, 4, 6)), isTrue);
      expect(isCzechPublicHoliday(DateTime.utc(2027, 3, 26)), isTrue);
      expect(isCzechPublicHoliday(DateTime.utc(2027, 3, 29)), isTrue);
      expect(isCzechPublicHoliday(DateTime.utc(2026, 4, 7)), isFalse);
      expect(
        workingDayBefore(DateTime.utc(2026, 4, 7, 23), 1),
        DateTime.utc(2026, 4, 2),
      );
      expect(
        workingDayBefore(DateTime.utc(2026, 12, 28), 1),
        DateTime.utc(2026, 12, 23),
      );
    },
  );

  test(
    'future recomputation preserves consumed units and can end treatment',
    () {
      final plan = isoprinosin();
      final before = medicationChange(plan);
      final history = MedicationHistory.find(
        CalendarSnapshot([medicationCalendar], medicationResources(before)),
        before.state.id,
      )!;
      final instant = plan.instant(DateTime.utc(2026, 12, 3, 12))!;
      final used = history.usageBefore(instant);
      expect(used.units, {0: 4});
      expect(used.last, DateTime.utc(2026, 12, 3, 7));
      final revised = isoprinosin(
        packs: const [
          MedicationPack(10, 3, [720, 1140]),
        ],
        skips: [DateTime.utc(2026, 12, 4)],
      );
      final after = scheduleMedication(revised, cutoff: instant, usage: used);
      expect(after.doses.map((dose) => (dose.at, dose.units)), [
        (DateTime.utc(2026, 12, 3, 12), 3),
        (DateTime.utc(2026, 12, 3, 19), 3),
      ]);
      expect(after.callBeforeCutoff, isTrue);
      final ended = scheduleMedication(
        revised,
        cutoff: instant,
        usage: used,
        ended: true,
      );
      expect(ended.doses, isEmpty);
      expect(ended.last, used.last);
      expect(ended.call, isNull);
    },
  );

  test('medication metadata round-trips and the series work without it', () {
    final plan = isoprinosin(contacts: true);
    final change = medicationChange(plan);
    final resources = medicationResources(change);
    final standardOnly = <CalendarResource>[];
    expect(resources, hasLength(7));
    for (final (index, resource) in resources.indexed) {
      final doc = resource.parse();
      expect(doc.serialize(), resource.raw);
      final root = doc.calendars.single;
      final event = root.components('VEVENT').single;
      final state = MedicationState.read(event)!;
      expect(state.encode(), change.state.encode());
      expect(state.plan.person, 'Anička');
      expect(state.plan.doctor, 'MUDr. Nováková');
      expect(state.plan.phone, '603 123 456');
      expect(eventKindOf(event), EventKind.medication);
      expect(event.property('CATEGORIES')?.text, 'Medication');
      expect(event.property('TRANSP')?.rawValue, 'TRANSPARENT');
      expect(
        event.components('VALARM').single.property('TRIGGER')?.rawValue,
        'PT0S',
      );
      if (index < 6) {
        expect(event.property('SUMMARY')?.text, startsWith('Isoprinosin '));
        expect(event.property('SUMMARY')?.text, endsWith('(Anička)'));
        expect(event.property('DURATION')?.rawValue, 'PT30M');
        expect(
          event.property('RRULE')?.rawValue,
          startsWith('FREQ=DAILY;COUNT='),
        );
      } else {
        expect(
          event.property('SUMMARY')?.text,
          'Call for the next pack: Isoprinosin (Anička), MUDr. Nováková, 603 123 456',
        );
        expect(
          event.property('DESCRIPTION')?.text,
          contains('Phone 603 123 456'),
        );
      }
      var plain = event;
      for (final name in [
        medicationIdProperty,
        medicationPlanProperty,
        medicationDoseProperty,
      ]) {
        plain = plain.setting(name, null);
      }
      standardOnly.add(
        CalendarResource(
          calendar: resource.calendar,
          href: resource.href,
          etag: resource.etag,
          raw: doc
              .replacing(
                root,
                root.withChildren([
                  for (final child in root.children)
                    if (identical(child, event)) plain else child,
                ]),
              )
              .serialize(),
        ),
      );
    }
    final expanded = EventIndex(
      CalendarSnapshot([medicationCalendar], standardOnly),
      plan.zone,
    ).between(DateTime.utc(2026, 12, 1), DateTime.utc(2026, 12, 31));
    final doses = expanded.where(
      (event) => event.title.startsWith('Isoprinosin'),
    );
    expect(
      doses.map((event) => wallIn(event.start, plan.zone)),
      scheduleMedication(plan).doses.map((dose) => dose.at),
    );
    expect(
      doses.every(
        (event) =>
            event.end.difference(event.start) == const Duration(minutes: 30),
      ),
      isTrue,
    );
    expect(expanded.every((event) => event.kind == EventKind.event), isTrue);
  });

  test('optional alarms and contact fields leave ordinary short titles', () {
    final original = medicationChange(isoprinosin(doseAlarm: false));
    final reminder = original.drafts.last;
    expect(reminder.title, 'Call for the next pack: Isoprinosin');
    expect(reminder.alarms, hasLength(1));
    expect(original.drafts.first.alarms, isEmpty);
    expect(original.drafts.first.title, 'Isoprinosin 2 tbl');
  });

  test('metadata preserves punctuation and notes while unsupported versions are read-only', () {
    final plan = MedicationPlan(
      name: 'Lék A, B; C',
      unit: 'tbl',
      start: DateTime.utc(2026, 12, 2, 19),
      zone: tz.getLocation('Europe/Prague'),
      packs: const [
        MedicationPack(10, 1, [1140], notes: 'Nalačno\nDruhá věta: ;,\\'),
      ],
    );
    final change = medicationChange(plan);
    final event = medicationResources(change).first
        .parse()
        .calendars
        .single
        .components('VEVENT')
        .single;
    expect(
      MedicationState.read(event)?.plan.packs.single.notes,
      plan.packs.single.notes,
    );
    final payload = change.state.encode();
    expect(payload, matches(r'^[A-Za-z0-9_-]+$'));
    final json = utf8.decode(base64Url.decode(base64Url.normalize(payload)));
    final invalid = event.setting(
      medicationPlanProperty,
      base64Url.encode(utf8.encode(json.replaceFirst('[1,', '[99,'))),
    );
    expect(eventKindOf(invalid), EventKind.event);
    expect(
      eventKindOf(event.setting(medicationPlanProperty, 'broken')),
      EventKind.event,
    );
    expect(
      eventKindOf(event.setting('CATEGORIES', 'LéK')),
      EventKind.medication,
    );
    expect(MedicationState.read(invalid), isNull);
  });
}
