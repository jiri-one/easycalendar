import 'dart:convert';

import 'package:intl/intl.dart';

import 'event_edit.dart';
import 'invitation.dart';

enum CalendarLanguage { system, cs, en }

enum CalendarFormats { system, language }

String? calendarMessageLanguage(String? locale) =>
    switch (locale?.split(RegExp(r'[-_.@]')).first.toLowerCase()) {
      'cs' => 'cs',
      null => null,
      _ => 'en',
    };

enum GridZoom {
  month('monthZoom', 1, 8, 2),
  week('weekZoom', -4, 6, 0);

  const GridZoom(this.key, this.min, this.max, this.initial);

  final String key;
  final int min;
  final int max;
  final int initial;
}

enum CalendarView {
  month(42, GridZoom.month),
  week(7, GridZoom.week),
  agenda(35, null);

  const CalendarView(this.days, this.zoom);

  final int days;
  final GridZoom? zoom;
}

enum FirstWeekday {
  system(null),
  monday(DateTime.monday),
  sunday(DateTime.sunday),
  saturday(DateTime.saturday);

  const FirstWeekday(this.day);
  final int? day;
}

class CalendarPreferences {
  const CalendarPreferences([this.values = const {}]);

  final Map<String, String> values;

  CalendarLanguage get language =>
      CalendarLanguage.values.asNameMap()[values['language']] ??
      CalendarLanguage.system;
  CalendarFormats get formats =>
      CalendarFormats.values.asNameMap()[values['dateFormats']] ??
      CalendarFormats.system;
  FirstWeekday get firstWeekday =>
      FirstWeekday.values.asNameMap()[values['firstWeekday']] ??
      FirstWeekday.system;
  bool get weekNumbers => values['weekNumbers'] == 'true';
  bool get agendaCollapsed => values['agendaCollapsed'] == 'true';
  bool get sidebar => values['sidebar'] != 'false';
  bool get remindersEnabled => values['remindersEnabled'] != 'false';
  bool get reminderSound => values['reminderSound'] != 'false';
  CalendarView get view =>
      CalendarView.values.asNameMap()[values['view']] ?? CalendarView.month;
  int zoom(GridZoom grid) =>
      (int.tryParse(values[grid.key] ?? '') ?? grid.initial).clamp(
        grid.min,
        grid.max,
      );
  String? get fontFamily =>
      values['customFont'] == 'true' ? values['fontFamily'] : null;
  double get fontPoints {
    final value = double.tryParse(values['fontPoints'] ?? '');
    return value != null && value >= 8 && value <= 24 ? value : 12;
  }

  ReplyDelivery get replyDelivery =>
      ReplyDelivery.values.asNameMap()[values['replyDelivery']] ??
      ReplyDelivery.ask;
  // Unchecked, so the settings can reject an invalid address instead of dropping it.
  Set<String> get aliasTokens => {
    for (final token in (values['calendarAliases'] ?? '').split(
      RegExp(r'[,\s]+'),
    ))
      if (token.isNotEmpty) token,
  };
  Uri? get lastCalendar => Uri.tryParse(values['lastCalendar'] ?? '');
  List<EventAlarm> defaultAlarms({required bool allDay}) => decodeDefaultAlarms(
    values[allDay ? 'allDayReminders' : 'timedReminders'],
    allDay: allDay,
  );

  @override
  bool operator ==(Object other) =>
      other is CalendarPreferences &&
      other.values.length == values.length &&
      values.entries.every((entry) => other.values[entry.key] == entry.value);

  @override
  int get hashCode => Object.hashAllUnordered([
    for (final entry in values.entries) Object.hash(entry.key, entry.value),
  ]);
}

Map<String, String> encodeDefaultAlarms(
  List<EventAlarm> timed,
  List<EventAlarm> allDay,
) {
  String encode(List<EventAlarm> alarms) =>
      jsonEncode([for (final alarm in alarms) alarm.before!.inSeconds]);
  return {'timedReminders': encode(timed), 'allDayReminders': encode(allDay)};
}

String? dateLocale(String? posix) {
  if (posix == null) return null;
  final name = posix.split(RegExp(r'[.@]')).first.replaceAll('-', '_');
  if (!RegExp(r'^[a-zA-Z]{2,3}(_[a-zA-Z]{2,4}){0,2}$').hasMatch(name)) {
    return null;
  }
  return Intl.verifiedLocale(
    name,
    DateFormat.localeExists,
    onFailure: (_) => null,
  );
}

int? posixWeekday(int origin, int offset) {
  if (offset < 1 || offset > 7) return null;
  final originDay = switch (origin) {
    19971130 => DateTime.sunday,
    19971201 => DateTime.monday,
    _ => null,
  };
  return originDay == null ? null : (originDay + offset - 2) % 7 + 1;
}

int calendarWeekNumber(DateTime date, int firstWeekday, int minimumDays) {
  DateTime firstWeek(int year) {
    final pivot = DateTime.utc(
      year,
      1,
      firstWeekday == DateTime.monday ? 4 : minimumDays,
    );
    return DateTime.utc(
      year,
      1,
      pivot.day - (pivot.weekday - firstWeekday) % 7,
    );
  }

  final day = DateTime.utc(date.year, date.month, date.day);
  final current = firstWeek(date.year);
  if (!day.isBefore(firstWeek(date.year + 1))) return 1;
  final first = day.isBefore(current) ? firstWeek(date.year - 1) : current;
  return day.difference(first).inDays ~/ 7 + 1;
}
