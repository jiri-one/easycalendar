import 'package:easycalendar/core/czech_holidays.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recognizes all fixed Czech public holidays', () {
    final fixed = {
      (1, 1): CzechHoliday.newYear,
      (5, 1): CzechHoliday.labourDay,
      (5, 8): CzechHoliday.victoryDay,
      (7, 5): CzechHoliday.cyrilAndMethodius,
      (7, 6): CzechHoliday.janHus,
      (9, 28): CzechHoliday.czechStatehood,
      (10, 28): CzechHoliday.independentCzechoslovakState,
      (11, 17): CzechHoliday.freedomAndDemocracy,
      (12, 24): CzechHoliday.christmasEve,
      (12, 25): CzechHoliday.christmasFirstDay,
      (12, 26): CzechHoliday.christmasSecondDay,
    };
    for (final MapEntry(key: (month, day), value: expected) in fixed.entries) {
      final date = DateTime.utc(2026, month, day);
      expect(czechPublicHoliday(date), expected);
      expect(isCzechPublicHoliday(date), isTrue);
      expect(isNonWorkingDay(date), isTrue);
    }
  });

  test('computes movable Easter holidays across years', () {
    final easters = [
      (2024, (3, 29), (4, 1)),
      (2025, (4, 18), (4, 21)),
      (2026, (4, 3), (4, 6)),
      (2027, (3, 26), (3, 29)),
      (2028, (4, 14), (4, 17)),
    ];
    for (final (year, (gfMonth, gfDay), (emMonth, emDay)) in easters) {
      expect(
        czechPublicHoliday(DateTime.utc(year, gfMonth, gfDay)),
        CzechHoliday.goodFriday,
      );
      expect(
        czechPublicHoliday(DateTime.utc(year, emMonth, emDay)),
        CzechHoliday.easterMonday,
      );
      // Easter Sunday itself is a weekend, not one of the two Easter public holidays.
      expect(
        czechPublicHoliday(
          DateTime.utc(year, gfMonth, gfDay).add(const Duration(days: 2)),
        ),
        isNull,
      );
    }
  });

  test('distinguishes working weekdays, weekends and weekday holidays', () {
    // Tue 2026-12-15: ordinary working day.
    final workday = DateTime.utc(2026, 12, 15);
    expect(isWeekend(workday), isFalse);
    expect(isCzechPublicHoliday(workday), isFalse);
    expect(isNonWorkingDay(workday), isFalse);

    // Sat 2026-12-19 & Sun 2026-12-20: ordinary weekend.
    for (final day in [
      DateTime.utc(2026, 12, 19),
      DateTime.utc(2026, 12, 20),
    ]) {
      expect(isWeekend(day), isTrue);
      expect(isCzechPublicHoliday(day), isFalse);
      expect(isNonWorkingDay(day), isTrue);
    }

    // Thu 2026-12-24: weekday public holiday.
    final christmasEve = DateTime.utc(2026, 12, 24);
    expect(isWeekend(christmasEve), isFalse);
    expect(czechPublicHoliday(christmasEve), CzechHoliday.christmasEve);
    expect(isNonWorkingDay(christmasEve), isTrue);

    // Sat 2026-12-26: public holiday falling on a weekend.
    final boxingDay = DateTime.utc(2026, 12, 26);
    expect(isWeekend(boxingDay), isTrue);
    expect(czechPublicHoliday(boxingDay), CzechHoliday.christmasSecondDay);
    expect(isNonWorkingDay(boxingDay), isTrue);
  });
}
