import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(initializeDateFormatting);

  test('resolves POSIX time locales with distinct English formats', () {
    expect(dateLocale('cs_CZ.UTF-8'), 'cs');
    expect(dateLocale('en_GB.UTF-8'), 'en_GB');
    expect(dateLocale('en_US.UTF-8'), 'en_US');
    for (final locale in ['C', 'C.UTF-8', 'POSIX', 'zz_ZZ.UTF-8', '']) {
      expect(dateLocale(locale), isNull);
    }
  });

  test('decodes first weekday from both glibc origins', () {
    expect(posixWeekday(19971130, 2), DateTime.monday);
    expect(posixWeekday(19971130, 1), DateTime.sunday);
    expect(posixWeekday(19971130, 7), DateTime.saturday);
    expect(posixWeekday(19971201, 1), DateTime.monday);
    expect(posixWeekday(19971201, 7), DateTime.sunday);
    expect(posixWeekday(0, 1), isNull);
    expect(posixWeekday(19971130, 0), isNull);
  });

  test('numbers ISO and locale weeks across the year boundary', () {
    int iso(DateTime day) => calendarWeekNumber(day, DateTime.monday, 1);
    expect(iso(DateTime.utc(2020, 12, 31)), 53);
    expect(iso(DateTime.utc(2021, 1, 1)), 53);
    expect(iso(DateTime.utc(2021, 1, 4)), 1);
    expect(iso(DateTime.utc(2024, 12, 30)), 1);
    final saturday = DateTime.utc(2021, 1, 2);
    expect(calendarWeekNumber(saturday, DateTime.saturday, 1), 2);
    expect(calendarWeekNumber(saturday, DateTime.saturday, 4), 1);
    expect(calendarWeekNumber(saturday, DateTime.sunday, 1), 1);
    expect(
      calendarWeekNumber(DateTime.utc(2020, 12, 27), DateTime.sunday, 1),
      1,
    );
  });
}
