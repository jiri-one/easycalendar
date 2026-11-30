import 'package:material_ui/material_ui.dart';

import '../core/calendar_preferences.dart';
import '../platform/desktop.dart';

class CalendarDisplay extends InheritedWidget {
  const CalendarDisplay({
    super.key,
    required super.child,
    required this.preferences,
    required this.desktop,
    required this.save,
  });

  final CalendarPreferences preferences;
  final DesktopAppearance desktop;
  final Future<void> Function(Map<String, String>)? save;

  static CalendarDisplay? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CalendarDisplay>();

  @override
  bool updateShouldNotify(CalendarDisplay oldWidget) =>
      preferences != oldWidget.preferences ||
      desktop != oldWidget.desktop ||
      save != oldWidget.save;
}
