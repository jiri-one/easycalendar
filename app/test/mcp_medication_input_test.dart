import 'dart:convert';
import 'dart:typed_data';

import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/core/medication_text.dart';
import 'package:easycalendar/mcp/errors.dart';
import 'package:easycalendar/mcp/medication_input.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/medication.dart';

void main() {
  setUpAll(zones.initializeTimeZones);
  final calendar = Uri.parse('https://fixture.invalid/c/');
  final now = DateTime.utc(2026, 12, 2);
  const input = {
    'name': ' Imunor ',
    'unitPreset': 'vial',
    'start': '2026-12-03T06:30',
    'timeZone': 'Europe/Prague',
    'person': ' Anička ',
    'doctor': ' MUDr. Nováková',
    'phone': '603 123 456',
    'packs': [
      {
        'units': 3.5,
        'unitsPerDose': 2,
        'times': ['06:30'],
        'weekdays': [4, 1],
      },
      {
        'units': 4,
        'unitsPerDose': 1,
        'times': ['06:30'],
        'notes': ' Nalačno ',
      },
    ],
    'skips': ['2026-12-07'],
    'doseReminder': false,
    'callReminder': {'enabled': true, 'workingDays': 0, 'time': '09:15'},
  };

  test('dose record requires recurrenceId only for a recurring dose', () {
    final recurring = medicationResources(medicationChange(isoprinosin()))
        .first;
    final bytes = ByteData(8)
      ..setInt64(0, medicationNow.millisecondsSinceEpoch);
    final id = base64Url
        .encode(bytes.buffer.asUint8List())
        .replaceFirst('=', '');
    expect(medicationDoseAnchor(recurring, id), medicationNow);
    expect(
      () => medicationDoseAnchor(recurring, null),
      throwsA(MedicationDoseProblem.recurrenceId),
    );
    final single = medicationResources(
      medicationChange(
        isoprinosin(
          packs: const [
            MedicationPack(1, 1, [1140]),
          ],
          callLead: null,
        ),
      ),
    ).single;
    expect(medicationDoseAnchor(single, null), isNull);
    expect(
      () => medicationDoseAnchor(single, id),
      throwsA(MedicationDoseProblem.recurrenceId),
    );
  });

  test(
    'save input round-trips dose changes and refuses a continuing first entry',
    () {
      const first = {
        'units': 50,
        'unitsPerDose': 2,
        'times': ['07:00'],
      };
      const second = {
        'units': 50,
        'unitsPerDose': 1,
        'times': ['19:00'],
        'weekdays': [5],
        'continuesPreviousPack': true,
      };
      final plan = medicationPlanInput({
        ...input,
        'packs': [first, second],
      }, tz.UTC);
      final encoded = medicationPlanJson(plan, calendar);
      final entries = (encoded['packs'] as List).cast<Map>();
      expect(entries.first.containsKey('continuesPreviousPack'), false);
      expect(entries.last['continuesPreviousPack'], true);
      expect(plan.packs.last.weekdays, [5]);
      expect(plan.packNumbers, [0, 0]);
      expect(
        medicationPlanJson(medicationPlanInput(encoded, tz.UTC), calendar),
        encoded,
      );
      expect(
        () => medicationPlanInput({
          ...input,
          'packs': [second],
        }, tz.UTC),
        throwsA(MedicationProblem.firstPackContinuation),
      );
    },
  );

  test('round-trips skips, time zone, weekday/decimal packs, contacts and unit choices', () {
    final plan = medicationPlanInput(input, tz.UTC);
    expect(plan.name, 'Imunor');
    expect(plan.packs.first.weekdays, [1, 4]);
    expect(plan.packs.first.units, 3.5);
    expect(plan.packs.last.notes, 'Nalačno');
    expect(plan.skips, [DateTime.utc(2026, 12, 7)]);
    expect(plan.callTime, 555);
    expect(plan.doseAlarm, false);

    final encoded = medicationPlanJson(plan, calendar);
    final decoded = medicationPlanInput(
      encoded,
      tz.UTC,
      existingZone: plan.zone,
    );
    expect(medicationPlanJson(decoded, calendar), encoded);
    final custom = {...input}..remove('unitPreset');
    expect(
      medicationPlanJson(
        medicationPlanInput({...custom, 'unit': 'ml'}, tz.UTC),
        calendar,
      ),
      containsPair('unit', 'ml'),
    );
    expect(
      () => medicationPlanInput(
        {...input, 'timeZone': 'UTC'},
        tz.UTC,
        existingZone: plan.zone,
      ),
      throwsA(isA<ToolFailure>()),
    );
    expect(
      () => medicationPlanInput({...input, 'timeZone': 'Mars/Olympus'}, tz.UTC),
      throwsA(
        isA<ToolFailure>().having(
          (error) => error.message,
          'message',
          contains('time zone'),
        ),
      ),
    );
  });

  test(
    'calendar preferences and separate POSIX locale categories control texts',
    () async {
      final text = await medicationTextFor(const CalendarPreferences(), {
        'LANG': 'en_US.UTF-8',
        'LC_MESSAGES': 'cs_CZ.UTF-8',
        'LC_TIME': 'en_US.UTF-8',
      });
      final english = await medicationTextFor(
        const CalendarPreferences({'language': 'en'}),
        {'LC_ALL': 'cs_CZ.UTF-8', 'LC_MESSAGES': 'en_US.UTF-8'},
      );
      final inherited = await medicationTextFor(
        const CalendarPreferences({'dateFormats': 'language'}),
        {'LC_ALL': 'en_US.UTF-8', 'LC_MESSAGES': 'cs_CZ.UTF-8'},
      );
      expect(inherited.language, 'en');
      expect(text.moment(now), 'Wed 12/2/2026 12:00 AM');
      expect(english.moment(now), 'st 2. 12. 2026 00:00');
      expect(text.unit(MedicationUnit.sachet, 1.5), 'sáčku');
      expect(text.unit(MedicationUnit.tablet, 2), 'tablety');
      expect(text.unit(MedicationUnit.tablet, 5), 'tablet');
      expect(english.unit(MedicationUnit.vial, 1), 'vial');

      final plan = medicationPlanInput(input, tz.UTC);
      final preview = previewMedication(
        plan,
        usage: const MedicationUsage(),
        now: now,
      );
      final cs = MedicationChange.save(plan, calendar, preview, text, id: 'cs');
      final en = MedicationChange.save(
        plan,
        calendar,
        preview,
        english,
        id: 'en',
      );
      expect(cs.drafts.first.title, 'Imunor 2 lahvičky (Anička)');
      expect(cs.drafts.first.notes, contains('1. balení končí Thu'));
      expect(cs.drafts.last.notes, contains('Telefon 603 123 456'));
      expect(en.drafts.first.title, 'Imunor 2 vials (Anička)');
      expect(en.drafts.last.notes, contains('Phone 603 123 456'));
      expect(
        medicationSummaryJson(plan, preview.schedule, text)['splitDoses'],
        contains(containsPair('fromNextPack', 0.5)),
      );
    },
  );

  test(
    'validates temporal input and quantities using the form problem codes',
    () {
      expect(
        () => medicationPlanInput({...input, 'unit': 'ml'}, tz.UTC),
        throwsA(MedicationProblem.nameOrUnit),
      );
      expect(
        () => medicationPlanInput({
          ...input,
          'skips': ['2026-02-31'],
        }, tz.UTC),
        throwsA(MedicationProblem.skips),
      );
      final plan = medicationPlanInput({
        ...input,
        'start': '2026-03-29T02:30',
      }, tz.UTC);
      expect(
        () => scheduleMedication(plan),
        throwsA(MedicationProblem.firstDose),
      );
      expect(
        () => medicationCutoff('2026-03-29T02:30', plan.zone, now),
        throwsA(MedicationProblem.cutoff),
      );
      expect(
        medicationCutoff(
          '2026-12-02T18:00:00.123456Z',
          plan.zone,
          now,
        ).microsecond,
        456,
      );
      expect(
        medicationProblemMessage('en', MedicationProblem.times),
        contains('distinct dose times'),
      );
      expect(
        medicationProblemMessage('cs', MedicationProblem.times),
        contains('různé časy dávek'),
      );
    },
  );
}
