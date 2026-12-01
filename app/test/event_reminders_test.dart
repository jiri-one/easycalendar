import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/main.dart';
import 'package:easycalendar/ui/event_reminders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  setUpAll(initializeDateFormatting);

  testWidgets('absolute reminders format date-times and keep other values', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      EasyCalendarApp(
        locale: const Locale('en'),
        home: Builder(
          builder: (inner) {
            context = inner;
            return const SizedBox();
          },
        ),
      ),
    );
    String label(String trigger) => alarmLabel(
      context,
      EventAlarm.existing(
        IcalComponent.create('VALARM', [
          IcalProperty.value('ACTION', 'DISPLAY'),
          IcalProperty.value('TRIGGER', trigger),
        ]),
      ),
      false,
    );
    const fixed = 'Display · At a fixed time';
    expect(label('20261130T083000Z'), '$fixed · 11/30/2026 8:30\u202fAM UTC');
    expect(label('20261130T083060Z'), '$fixed · 11/30/2026 8:30\u202fAM UTC');
    expect(label('20261130T083000'), '$fixed · 11/30/2026 8:30\u202fAM');
    for (final raw in ['20261130', '20261340T083000Z', 'tomorrow']) {
      expect(label(raw), '$fixed · $raw');
    }
  });
}
