import 'calendar_time.dart';

enum CzechHoliday {
  newYear,
  goodFriday,
  easterMonday,
  labourDay,
  victoryDay,
  cyrilAndMethodius,
  janHus,
  czechStatehood,
  independentCzechoslovakState,
  freedomAndDemocracy,
  christmasEve,
  christmasFirstDay,
  christmasSecondDay,
}

bool isWeekend(DateTime date) =>
    date.weekday == DateTime.saturday || date.weekday == DateTime.sunday;

bool isCzechPublicHoliday(DateTime date) => czechPublicHoliday(date) != null;

bool isNonWorkingDay(DateTime date) =>
    isWeekend(date) || isCzechPublicHoliday(date);

CzechHoliday? czechPublicHoliday(DateTime date) {
  final fixed = switch (date.month * 100 + date.day) {
    101 => CzechHoliday.newYear,
    501 => CzechHoliday.labourDay,
    508 => CzechHoliday.victoryDay,
    705 => CzechHoliday.cyrilAndMethodius,
    706 => CzechHoliday.janHus,
    928 => CzechHoliday.czechStatehood,
    1028 => CzechHoliday.independentCzechoslovakState,
    1117 => CzechHoliday.freedomAndDemocracy,
    1224 => CzechHoliday.christmasEve,
    1225 => CzechHoliday.christmasFirstDay,
    1226 => CzechHoliday.christmasSecondDay,
    _ => null,
  };
  if (fixed != null) return fixed;
  if (date.month < 3 || date.month > 4) return null;
  final easter = _easterSunday(date.year);
  final day = dayOf(date);
  if (day == shiftDays(easter, -2)) return CzechHoliday.goodFriday;
  if (day == shiftDays(easter, 1)) return CzechHoliday.easterMonday;
  return null;
}

DateTime _easterSunday(int year) {
  final golden = year % 19;
  final century = year ~/ 100;
  final withinCentury = year % 100;
  final correction = (century - (century + 8) ~/ 25 + 1) ~/ 3;
  final moon = (19 * golden + century - century ~/ 4 - correction + 15) % 30;
  final weekday =
      (32 +
          2 * (century % 4) +
          2 * (withinCentury ~/ 4) -
          moon -
          withinCentury % 4) %
      7;
  final offset = (golden + 11 * moon + 22 * weekday) ~/ 451;
  final march = moon + weekday - 7 * offset + 114;
  return DateTime.utc(year, march ~/ 31, march % 31 + 1);
}
