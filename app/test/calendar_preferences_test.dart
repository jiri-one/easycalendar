import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/invitation.dart';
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

  test('reads typed values and compares by content', () {
    const empty = CalendarPreferences();
    expect(empty.replyDelivery, ReplyDelivery.ask);
    expect(empty.aliasTokens, isEmpty);
    expect(empty.lastCalendar, Uri());
    expect(empty.defaultAlarms(allDay: true), isEmpty);
    expect(empty.view, CalendarView.month);
    expect(empty.remindersEnabled, isTrue);
    expect(empty.reminderSound, isTrue);
    expect(
      const CalendarPreferences({'remindersEnabled': 'false'}).remindersEnabled,
      isFalse,
    );
    expect(
      const CalendarPreferences({'reminderSound': 'false'}).reminderSound,
      isFalse,
    );
    expect(const CalendarPreferences({'view': 'day'}).view, CalendarView.month);
    final stored = CalendarPreferences({
      'view': 'agenda',
      'replyDelivery': 'smtp',
      'calendarAliases':
          ' me@example.invalid,,not-an-address\nme@example.invalid ',
      'lastCalendar': 'https://example.invalid/work/',
      ...encodeDefaultAlarms(
        [const EventAlarm.before(Duration(minutes: 30))],
        [const EventAlarm.before(Duration(hours: -9))],
      ),
    });
    expect(stored.view, CalendarView.agenda);
    expect(stored.replyDelivery, ReplyDelivery.smtp);
    expect(stored.aliasTokens, ['me@example.invalid', 'not-an-address']);
    expect(stored.lastCalendar, Uri.parse('https://example.invalid/work/'));
    expect(stored.values['timedReminders'], '[1800]');
    expect(stored.values['allDayReminders'], '[-32400]');
    expect(
      stored.defaultAlarms(allDay: false).single.before,
      const Duration(minutes: 30),
    );
    expect(
      stored.defaultAlarms(allDay: true).single.before,
      const Duration(hours: -9),
    );

    final copy = CalendarPreferences({...stored.values});
    expect(copy, stored);
    expect(copy.hashCode, stored.hashCode);
    expect(
      CalendarPreferences({...stored.values, 'sidebar': 'false'}),
      isNot(stored),
    );
    expect(const CalendarPreferences({'sidebar': ''}), isNot(empty));
  });
}
