import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../core/calendar.dart';
import '../core/calendar_time.dart';
import '../l10n/app_localizations.dart';

const ink = Color(0xff141414);
const rule = Color(0xffd1d1d1);
const wash = Color(0xfff3f3f3);
const secondaryInk = Color(0xff555555);

ThemeData calendarTheme(String? font) {
  final theme = ThemeData(
    fontFamily: font,
    colorScheme: const ColorScheme.light(
      primary: ink,
      onPrimary: Colors.white,
      secondary: ink,
      surface: Colors.white,
      onSurface: ink,
      error: ink,
      onError: Colors.white,
      outline: ink,
      outlineVariant: rule,
    ),
    scaffoldBackgroundColor: Colors.white,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: wash,
    dividerColor: rule,
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {TargetPlatform.linux: _InstantPageTransition()},
    ),
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(4)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(4)),
        borderSide: BorderSide(color: ink, width: 2),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        animationDuration: Duration.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        animationDuration: Duration.zero,
        side: const BorderSide(color: ink),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        animationDuration: Duration.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
    ),
  );
  final text = theme.textTheme;
  return theme.copyWith(
    textTheme: text.copyWith(
      bodyMedium: text.bodyMedium?.copyWith(fontSize: 15),
      bodyLarge: text.bodyLarge?.copyWith(fontSize: 17),
      labelLarge: text.labelLarge?.copyWith(fontSize: 15),
    ),
  );
}

TextStyle? controlText(
  BuildContext context,
  double size, [
  FontWeight? weight,
]) =>
    Theme.of(context).textTheme.labelLarge
        ?.copyWith(fontSize: size, fontWeight: weight);

class _InstantPageTransition extends PageTransitionsBuilder {
  const _InstantPageTransition();

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

class Dates {
  Dates(BuildContext context)
    : l10n = AppLocalizations.of(context),
      locale = Localizations.localeOf(context).toLanguageTag(),
      firstWeekday =
          (MaterialLocalizations.of(context).firstDayOfWeekIndex + 6) % 7 + 1;

  final AppLocalizations l10n;
  final String locale;
  final int firstWeekday;

  String _format(String pattern, DateTime date) =>
      DateFormat(pattern, locale).format(date);

  String time(DateTime date) => _format('HH:mm', date);
  String month(DateTime date) => _format('LLLL', date);
  String monthYear(DateTime date) => _format('LLLL yyyy', date);
  String weekday(DateTime date) => _format('EEE', date);
  String fullDay(DateTime date) => DateFormat.MMMMEEEEd(locale).format(date);
  String shortDay(DateTime date) => DateFormat.MMMd(locale).format(date);

  String capitalized(String value) =>
      value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);

  String relative(DateTime day, DateTime today) {
    return switch (day.difference(today).inDays) {
      -1 => l10n.yesterday,
      0 => l10n.today,
      1 => l10n.tomorrow,
      _ => capitalized(fullDay(day)),
    };
  }

  String range(CalendarEvent event, DateTime today) {
    final start = dayOf(event.start);
    final end = event.allDay && event.end.isAfter(event.start)
        ? shiftDays(dayOf(event.end), -1)
        : dayOf(event.end);
    final first = relative(start, today);
    if (event.allDay) {
      return start == end ? first : '$first – ${relative(end, today)}';
    }
    final from = time(event.start);
    final to = time(event.end);
    if (start != end) return '$first, $from – ${relative(end, today)}, $to';
    return event.start.isAtSameMomentAs(event.end)
        ? '$first, $from'
        : '$first, $from–$to';
  }
}

String eventTitle(CalendarEvent event, AppLocalizations l10n) =>
    event.title.isEmpty ? l10n.untitled : event.title;

class CalendarMarker extends StatelessWidget {
  const CalendarMarker(this.calendar, {super.key, this.size = 8});

  final CalendarInfo calendar;
  final double size;

  @override
  Widget build(BuildContext context) {
    final raw = calendar.color;
    final hex =
        raw != null && RegExp(r'^#[\da-fA-F]{6}([\da-fA-F]{2})?$').hasMatch(raw)
        ? int.parse(raw.substring(1, 7), radix: 16)
        : null;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: hex == null ? Colors.white : Color(0xff000000 | hex),
        shape: BoxShape.circle,
        border: Border.all(color: ink),
      ),
    );
  }
}

class OutlinedPanel extends StatelessWidget {
  const OutlinedPanel({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    shape: RoundedRectangleBorder(
      side: const BorderSide(color: ink, width: 1.5),
      borderRadius: BorderRadius.circular(7),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

bool onDay(CalendarEvent event, DateTime day) {
  final start = dayOf(event.start);
  final end = dayOf(event.end);
  if (day.isBefore(start) || day.isAfter(end)) return false;
  return day != end ||
      day == start ||
      (!event.allDay &&
          (event.end.hour != 0 ||
              event.end.minute != 0 ||
              event.end.second != 0));
}

bool spansDays(CalendarEvent event) =>
    event.allDay || onDay(event, shiftDays(dayOf(event.start), 1));
