import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../core/calendar.dart';
import '../core/calendar_preferences.dart';
import '../core/calendar_time.dart';
import '../core/czech_holidays.dart';
import '../l10n/app_localizations.dart';
import 'calendar_display.dart';

const ink = Color(0xff141414);
const rule = Color(0xffd1d1d1);
const nonWorkingWash = Color(0xffeeeeee);
const wash = Color(0xfff3f3f3);
const secondaryInk = Color(0xff484848);

Widget _focusLayer(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) => states.contains(WidgetState.focused)
    ? FocusOutline(around: true, child: child ?? const SizedBox.shrink())
    : child ?? const SizedBox.shrink();

// For buttons too tight for the theme's outer ring; FocusOutlineWhenFocused draws one inside them.
Widget withoutFocusLayer(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) => child ?? const SizedBox.shrink();

class FocusOutline extends StatelessWidget {
  const FocusOutline({
    super.key,
    required this.child,
    this.enabled = true,
    this.around = false,
  });
  final Widget child;
  final bool enabled;
  // A button's label fills its foreground, so the ring goes outside it, into the padding.
  final bool around;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: enabled ? _FocusPainter(around: around) : null,
    child: child,
  );
}

class FocusOutlineWhenFocused extends StatefulWidget {
  const FocusOutlineWhenFocused({super.key, required this.child});
  final Widget child;

  @override
  State<FocusOutlineWhenFocused> createState() =>
      _FocusOutlineWhenFocusedState();
}

class _FocusOutlineWhenFocusedState extends State<FocusOutlineWhenFocused> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (focused) => setState(() => _focused = focused),
    child: FocusOutline(enabled: _focused, child: widget.child),
  );
}

class _FocusPainter extends CustomPainter {
  const _FocusPainter({this.around = false});

  final bool around;

  @override
  void paint(Canvas canvas, Size size) {
    if (!around && (size.width <= 6 || size.height <= 6)) return;
    final box = Offset.zero & size;
    final brush = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        around ? box.inflate(2) : box.deflate(3),
        const Radius.circular(3),
      ),
      brush..color = Colors.white,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        around ? box.inflate(4) : box.deflate(1),
        const Radius.circular(4),
      ),
      brush..color = Colors.black,
    );
  }

  @override
  bool shouldRepaint(_FocusPainter oldDelegate) => around != oldDelegate.around;
}

ThemeData calendarTheme(String? font, {double controlScale = 1}) {
  final controlHeight = 36.0 * controlScale;
  final theme = ThemeData(
    fontFamily: font,
    iconTheme: const IconThemeData(applyTextScaling: true),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: Size.square(controlHeight),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ).copyWith(foregroundBuilder: _focusLayer),
    ),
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
    timePickerTheme: TimePickerThemeData(
      dayPeriodColor: ink,
      dayPeriodTextColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.selected) ? Colors.white : ink,
      ),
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
    menuButtonTheme: const MenuButtonThemeData(
      style: ButtonStyle(foregroundBuilder: _focusLayer),
    ),
    // Passing the mouse over the date picker should not redraw the e-ink panel.
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 500),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        animationDuration: Duration.zero,
        minimumSize: Size(48, controlHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ).copyWith(foregroundBuilder: _focusLayer),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        animationDuration: Duration.zero,
        minimumSize: Size(48, controlHeight),
        side: const BorderSide(color: ink),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ).copyWith(foregroundBuilder: _focusLayer),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        animationDuration: Duration.zero,
        minimumSize: Size(48, controlHeight),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ).copyWith(foregroundBuilder: _focusLayer),
    ),
  );
  final text = theme.textTheme;
  // Material's largest sizes crowd the header and popovers at large desktop font sizes.
  return theme.copyWith(
    textTheme: text.copyWith(
      headlineMedium: text.headlineMedium?.copyWith(fontSize: 24),
      headlineSmall: text.headlineSmall?.copyWith(fontSize: 20),
      titleLarge: text.titleLarge?.copyWith(fontSize: 19),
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

final _formats = <(String, String), DateFormat>{};
final _csHolidays = lookupAppLocalizations(const Locale('cs'));
final _enHolidays = lookupAppLocalizations(const Locale('en'));

// Each chip formats dates on every build, and building a DateFormat parses its pattern.
DateFormat _cachedFormat(String pattern, String locale) =>
    _formats[(pattern, locale)] ??= DateFormat(pattern, locale);

class Dates {
  factory Dates(BuildContext context) {
    final display = CalendarDisplay.of(context);
    final desktop = display?.desktop;
    final preferences = display?.preferences ?? const CalendarPreferences();
    final ui = Localizations.localeOf(context).toLanguageTag();
    final system = dateLocale(desktop?.timeLocale);
    final useSystemFormats =
        preferences.formats == CalendarFormats.system && system != null;
    final locale = useSystemFormats ? system : ui;
    final symbols = _cachedFormat('yMd', locale).dateSymbols;
    final systemWeekday = system == null ? null : desktop?.firstWeekday;
    final firstWeekday =
        preferences.firstWeekday.day ??
        systemWeekday ??
        _cachedFormat('yMd', system ?? ui).dateSymbols.FIRSTDAYOFWEEK + 1;
    final minimumDays = useSystemFormats ? desktop?.minimumDays : null;
    return Dates._(
      AppLocalizations.of(context),
      locale,
      firstWeekday,
      minimumDays != null && minimumDays >= 1 && minimumDays <= 7
          ? minimumDays
          : symbols.FIRSTWEEKCUTOFFDAY == 3
          ? 4
          : 1,
      preferences.weekNumbers,
    );
  }

  Dates._(
    this.l10n,
    this.locale,
    this.firstWeekday,
    this.minimumDays,
    this.weekNumbers,
  );

  final AppLocalizations l10n;
  final String locale;
  final int firstWeekday;
  final int minimumDays;
  final bool weekNumbers;

  String _format(String pattern, DateTime date) =>
      _cachedFormat(pattern, locale).format(date);

  late final DateFormat dateFormat = _cachedFormat('yMd', locale);
  late final bool twelveHour = _cachedFormat(
    'jm',
    locale,
  ).pattern!.contains('a');
  late final DateFormat clockFormat = _cachedFormat(
    twelveHour ? 'jm' : 'HH:mm',
    locale,
  );

  String time(DateTime date) => clockFormat.format(date);
  String shortDate(DateTime date) => dateFormat.format(date);
  String get dateHint => shortDate(DateTime.utc(2026, 11, 30));
  String month(DateTime date) => _format('LLLL', date);
  String monthYear(DateTime date) => _format('LLLL yyyy', date);
  String weekday(DateTime date) => _format('EEE', date);
  String fullDay(DateTime date) => _format('MMMMEEEEd', date);
  String shortDay(DateTime date) => _format('MMMd', date);
  AppLocalizations get _holidayL10n =>
      Intl.shortLocale(locale) == 'cs' ? _csHolidays : _enHolidays;
  String holidayShort(CzechHoliday holiday) =>
      _holidayShortLabel(holiday, _holidayL10n);
  String holidayFull(CzechHoliday holiday) =>
      _holidayFullLabel(holiday, _holidayL10n);
  String dayWithHoliday(
    DateTime day,
    CzechHoliday? holiday, {
    String separator = ', ',
  }) => holiday == null
      ? fullDay(day)
      : '${fullDay(day)}$separator${holidayFull(holiday)}';
  int weekNumber(DateTime date) =>
      calendarWeekNumber(date, firstWeekday, minimumDays);
  DateTime monthGridStart(DateTime date) =>
      weekOf(DateTime.utc(date.year, date.month), firstWeekday);

  String period(DateTime first, DateTime last, {bool includeYear = true}) {
    if (first.year != last.year) {
      return '${shortDate(first)} – ${shortDate(last)}';
    }
    if (Intl.shortLocale(locale) == 'cs') {
      return '${_format('d. M.', first)} – ${_format(includeYear ? 'd. M. y' : 'd. M.', last)}';
    }
    final end = includeYear ? _format('yMMMd', last) : shortDay(last);
    return '${shortDay(first)} – $end';
  }

  String weekTitle(DateTime first, DateTime last, {bool includeYear = true}) =>
      [
        if (weekNumbers) l10n.weekNumberLabel(weekNumber(first)),
        period(first, last, includeYear: includeYear),
      ].join(' · ');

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

  // Month chips draw all-day and multi-day events as boxes, so the tooltip says which one it is.
  String eventTime(CalendarEvent event) {
    if (!spansDays(event)) {
      final from = time(event.start);
      return event.start.isAtSameMomentAs(event.end)
          ? from
          : '$from–${time(event.end)}';
    }
    final first = dayOf(event.start);
    final last = lastDay(event);
    if (!event.allDay) {
      return '${shortDay(first)} ${time(event.start)} – '
          '${shortDay(last)} ${time(event.end)}';
    }
    return first == last
        ? l10n.allDay
        : period(first, last, includeYear: first.year != last.year);
  }

  String range(CalendarEvent event, DateTime today) {
    final start = dayOf(event.start);
    final end = lastDay(event);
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

double layoutScale(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(14) / 14;

double scaledExtent(BuildContext context, double extent) {
  final scale = layoutScale(context);
  return extent * (scale < 1 ? 1 : scale);
}

class WeekNumber extends StatelessWidget {
  const WeekNumber(this.number, {super.key});

  final int number;

  @override
  Widget build(BuildContext context) => Center(
    child: calendarTooltip(
      Dates(context).l10n.weekNumberLabel(number),
      child: Text(
        '$number',
        style: const TextStyle(color: secondaryInk, fontSize: 12),
      ),
    ),
  );
}

// Key names stay in English, as in the shortcut list.
String withKeys(String label, String keys) => '$label ($keys)';

String eventTitle(CalendarEvent event, AppLocalizations l10n) {
  var title = event.title.trim().isEmpty ? l10n.untitled : event.title;
  if (event.age case final age?) title = '$title ($age)';
  return event.cancelled ? '${l10n.invitationCancelledLabel} · $title' : title;
}

class CalendarToggleTile extends StatefulWidget {
  const CalendarToggleTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.leading,
    this.checkbox = false,
    this.contentPadding,
  });

  final Widget title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget? leading;
  final bool checkbox;
  final EdgeInsetsGeometry? contentPadding;

  @override
  State<CalendarToggleTile> createState() => _CalendarToggleTileState();
}

class _CalendarToggleTileState extends State<CalendarToggleTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final width = widget.checkbox ? 48.0 : 60.0;
    final control = widget.checkbox
        ? Checkbox(
            value: widget.value,
            onChanged: widget.onChanged == null
                ? null
                : (checked) => widget.onChanged!(checked ?? false),
          )
        : Switch(value: widget.value, onChanged: widget.onChanged);
    return MergeSemantics(
      child: InkWell(
        onTap: widget.onChanged == null
            ? null
            : () => widget.onChanged!(!widget.value),
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: Builder(
          builder: (context) {
            final row = ConstrainedBox(
              constraints: BoxConstraints(minHeight: scaledExtent(context, 48)),
              child: Padding(
                padding:
                    widget.contentPadding ??
                    const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    if (widget.leading case final marker?) ...[
                      marker,
                      const SizedBox(width: 14),
                    ],
                    Expanded(child: widget.title),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: scaledExtent(context, width),
                      height: scaledExtent(context, 48),
                      child: FittedBox(
                        child: ExcludeFocus(
                          child: SizedBox(
                            width: width,
                            height: 48,
                            child: control,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
            return _focused ? FocusOutline(child: row) : row;
          },
        ),
      ),
    );
  }
}

class CalendarMarker extends StatelessWidget {
  const CalendarMarker(
    this.calendar, {
    super.key,
    this.size = 8,
    this.announce = true,
  });

  final CalendarInfo calendar;
  final double size;
  final bool announce;

  static const horizontalInset = 4.0;
  static const verticalInsets = 3.0;

  static TextStyle textStyle(double size) => TextStyle(
    fontSize: size < 12 ? 12 : size,
    height: 1.05,
    color: ink,
    fontWeight: FontWeight.w800,
  );

  @override
  Widget build(BuildContext context) {
    final raw = calendar.color;
    final hex = raw != null && validCalendarColor(raw)
        ? int.parse(raw.substring(1, 7), radix: 16)
        : null;
    return calendarTooltip(
      AppLocalizations.of(context)
          .calendarTooltip(calendar.markerText, calendar.name),
      announce: announce,
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: horizontalInset - 1),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border(
              top: const BorderSide(color: ink),
              left: const BorderSide(color: ink),
              right: const BorderSide(color: ink),
              bottom: BorderSide(
                color: hex == null ? ink : Color(0xff000000 | hex),
                width: verticalInsets - 1,
              ),
            ),
          ),
          child: Text(calendar.markerText, maxLines: 1, style: textStyle(size)),
        ),
      ),
    );
  }
}

KeyEventResult closeTooltipsOnEscape(KeyEvent event) {
  if ((event is KeyDownEvent || event is KeyRepeatEvent) &&
      event.logicalKey == LogicalKeyboardKey.escape) {
    // RawTooltip consumes Escape while any tooltip is open.
    Tooltip.dismissAllToolTips();
  }
  return KeyEventResult.ignored;
}

Widget calendarTooltip(
  String message, {
  required Widget child,
  bool announce = true,
  bool control = false,
}) {
  final tooltip = RawTooltip(
    semanticsTooltip: announce ? message : null,
    hoverDelay: const Duration(milliseconds: 500),
    triggerMode: control
        ? TooltipTriggerMode.longPress
        : TooltipTriggerMode.manual,
    animationStyle: AnimationStyle.noAnimation,
    ignorePointer: true,
    positionDelegate: (details) => positionDependentBox(
      size: details.overlaySize,
      childSize: details.tooltipSize,
      target: details.target,
      verticalOffset: details.targetSize.height / 2 + 5,
      preferBelow: true,
    ),
    tooltipBuilder: (context, _) => Container(
      margin: const EdgeInsets.symmetric(horizontal: 8),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: ink,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        message,
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: Colors.white, fontSize: 13),
      ),
    ),
    child: child,
  );
  return control && announce ? MergeSemantics(child: tooltip) : tooltip;
}

Future<T?> showInstantDialog<T>(
  BuildContext context,
  WidgetBuilder builder, {
  Color barrierColor = Colors.transparent,
}) => showGeneralDialog<T>(
  context: context,
  barrierDismissible: true,
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  barrierColor: barrierColor,
  transitionDuration: Duration.zero,
  pageBuilder: (context, _, _) => builder(context),
);

class PasswordField extends StatefulWidget {
  const PasswordField({
    super.key,
    required this.controller,
    required this.enabled,
    required this.decoration,
    this.autofillHints,
    this.validator,
    this.onFieldSubmitted,
  });

  final TextEditingController controller;
  final bool enabled;
  final InputDecoration decoration;
  final Iterable<String>? autofillHints;
  final FormFieldValidator<String>? validator;
  final ValueChanged<String>? onFieldSubmitted;

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return TextFormField(
      controller: widget.controller,
      enabled: widget.enabled,
      autofillHints: widget.autofillHints,
      obscureText: !_visible,
      enableSuggestions: false,
      autocorrect: false,
      validator: widget.validator,
      onFieldSubmitted: widget.onFieldSubmitted,
      decoration: widget.decoration.copyWith(
        suffixIcon: IconButton(
          tooltip: _visible ? l.hidePassword : l.showPassword,
          onPressed: widget.enabled
              ? () => setState(() => _visible = !_visible)
              : null,
          icon: Icon(
            _visible
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
          ),
        ),
      ),
    );
  }
}

class CloseDialogButton extends StatelessWidget {
  const CloseDialogButton({super.key, this.visualDensity, this.enabled = true});

  final VisualDensity? visualDensity;
  final bool enabled;

  @override
  Widget build(BuildContext context) => calendarTooltip(
    withKeys(AppLocalizations.of(context).close, 'Esc'),
    control: true,
    child: IconButton(
      onPressed: enabled ? () => Navigator.pop(context) : null,
      visualDensity: visualDensity,
      icon: const Icon(Icons.close),
    ),
  );
}

class DialogHeader extends StatelessWidget {
  const DialogHeader(this.title, {super.key, this.style, this.enabled = true});

  final String title;
  final TextStyle? style;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(title, style: style)),
      CloseDialogButton(enabled: enabled),
    ],
  );
}

class DayNumberButton extends StatelessWidget {
  const DayNumberButton(
    this.day, {
    super.key,
    required this.label,
    required this.today,
    required this.marked,
    required this.muted,
    required this.onPressed,
    required this.minimumSize,
    required this.padding,
    required this.fontSize,
    this.fontWeight,
    this.textHeight,
  });

  final DateTime day;
  final String label;
  final bool today;
  final bool marked;
  final bool muted;
  final VoidCallback onPressed;
  final Size minimumSize;
  final EdgeInsetsGeometry padding;
  final double fontSize;
  final FontWeight? fontWeight;
  final double? textHeight;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: today
          ? Colors.white
          : muted
          ? secondaryInk
          : ink,
      backgroundColor: today ? ink : null,
      side: marked && !today ? const BorderSide(color: ink) : BorderSide.none,
      minimumSize: minimumSize,
      padding: padding,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: controlText(
        context,
        fontSize,
        fontWeight,
      )?.copyWith(height: textHeight),
    ),
    child: Text('${day.day}', semanticsLabel: label),
  );
}

String _holidayShortLabel(CzechHoliday holiday, AppLocalizations l10n) =>
    switch (holiday) {
      CzechHoliday.newYear => l10n.holidayNewYearShort,
      CzechHoliday.goodFriday => l10n.holidayGoodFriday,
      CzechHoliday.easterMonday => l10n.holidayEasterMonday,
      CzechHoliday.labourDay => l10n.holidayLabourDay,
      CzechHoliday.victoryDay => l10n.holidayVictoryDay,
      CzechHoliday.cyrilAndMethodius => l10n.holidayCyrilAndMethodiusShort,
      CzechHoliday.janHus => l10n.holidayJanHusShort,
      CzechHoliday.czechStatehood => l10n.holidayCzechStatehoodShort,
      CzechHoliday.independentCzechoslovakState =>
        l10n.holidayIndependentStateShort,
      CzechHoliday.freedomAndDemocracy => l10n.holidayFreedomAndDemocracyShort,
      CzechHoliday.christmasEve => l10n.holidayChristmasEve,
      CzechHoliday.christmasFirstDay => l10n.holidayChristmasFirstDay,
      CzechHoliday.christmasSecondDay => l10n.holidayChristmasSecondDay,
    };

String _holidayFullLabel(CzechHoliday holiday, AppLocalizations l10n) =>
    switch (holiday) {
      CzechHoliday.newYear => l10n.holidayNewYear,
      CzechHoliday.goodFriday => l10n.holidayGoodFriday,
      CzechHoliday.easterMonday => l10n.holidayEasterMonday,
      CzechHoliday.labourDay => l10n.holidayLabourDay,
      CzechHoliday.victoryDay => l10n.holidayVictoryDay,
      CzechHoliday.cyrilAndMethodius => l10n.holidayCyrilAndMethodius,
      CzechHoliday.janHus => l10n.holidayJanHus,
      CzechHoliday.czechStatehood => l10n.holidayCzechStatehood,
      CzechHoliday.independentCzechoslovakState => l10n.holidayIndependentState,
      CzechHoliday.freedomAndDemocracy => l10n.holidayFreedomAndDemocracy,
      CzechHoliday.christmasEve => l10n.holidayChristmasEve,
      CzechHoliday.christmasFirstDay => l10n.holidayChristmasFirstDay,
      CzechHoliday.christmasSecondDay => l10n.holidayChristmasSecondDay,
    };

class HolidayBadge extends StatelessWidget {
  const HolidayBadge(
    this.holiday, {
    super.key,
    this.full = false,
    this.muted = false,
    this.inverted = false,
    this.announce = true,
  });

  final CzechHoliday holiday;
  final bool full;
  final bool muted;
  final bool inverted;
  final bool announce;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final fullLabel = dates.holidayFull(holiday);
    final label = full ? fullLabel : dates.holidayShort(holiday);
    final borderColor = inverted
        ? Colors.white
        : muted
        ? secondaryInk
        : ink;
    final textColor = inverted
        ? ink
        : muted
        ? secondaryInk
        : ink;
    final box = Container(
      padding: EdgeInsets.symmetric(
        horizontal: full ? 6 : 4,
        vertical: full ? 1 : 0.5,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: borderColor),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        label,
        maxLines: full ? 2 : 1,
        softWrap: full,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: full ? 12 : 10,
          height: 1.15,
          fontWeight: muted ? FontWeight.w600 : FontWeight.w700,
          color: textColor,
        ),
      ),
    );
    final content = announce ? box : ExcludeSemantics(child: box);
    return full
        ? content
        : calendarTooltip(fullLabel, announce: false, child: content);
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

DateTime lastDay(CalendarEvent event) =>
    event.allDay && event.end.isAfter(event.start)
    ? shiftDays(dayOf(event.end), -1)
    : dayOf(event.end);

extension EventAccess on CalendarEvent {
  // Edits find the stored event by its UID, so an event without one stays read-only.
  bool get editable => !calendar.readOnly && source?.uid != null;
}
