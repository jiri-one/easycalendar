import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:easycalendar/data/account_service.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/data/reply_mail.dart';
import 'package:easycalendar/main.dart';
import 'package:easycalendar/ui/account_screen.dart';
import 'package:easycalendar/ui/calendar_management.dart';
import 'package:easycalendar/ui/event_editor.dart';
import 'package:easycalendar/ui/event_reminders.dart';
import 'package:easycalendar/ui/invitation_dialog.dart';
import 'package:easycalendar/ui/settings_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

const _needsSync =
    'The server may have saved part or all of the change. Sync to check the result.';
const _offline = 'The server is unavailable. Changes need a connection.';
const _storage = 'Local data could not be read or saved.';

final _personal = CalendarInfo(
  href: Uri.parse('https://example.invalid/personal/'),
  name: 'Personal',
  readOnly: false,
);

EventDraft _draft({String title = ''}) => EventDraft(
  calendar: _personal.href,
  times: EventTimes(
    DateTime.utc(2026, 12, 1, 9),
    DateTime.utc(2026, 12, 1, 10),
    allDay: false,
    tzid: 'Europe/Prague',
  ),
  title: title,
);

Future<void> _show(
  WidgetTester tester,
  Widget home, {
  Future<void> Function(Map<String, String>)? save,
}) async {
  await tester.pumpWidget(
    EasyCalendarApp(
      locale: const Locale('en'),
      home: home,
      savePreferences: save,
    ),
  );
  await tester.pumpAndSettle();
}

bool _enabled(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      ),
    )
    .enabled;

Future<void> _choose(WidgetTester tester, String field, String item) async {
  await tester.tap(find.byTooltip(field));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item).last);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    zones.initializeTimeZones();
    await initializeDateFormatting();
  });

  testWidgets(
    'quick add retries after a network failure but not before a sync',
    (tester) async {
      final failures = <Object>[
        CalendarError.network,
        CalendarError.writeNeedsSync,
      ];
      var saves = 0;
      await _show(
        tester,
        Scaffold(
          body: QuickAdd(
            draft: _draft(),
            calendars: [_personal],
            defaultAlarms: const [],
            caption: 'Tuesday',
            save: (_) async {
              saves++;
              throw failures.removeAt(0);
            },
          ),
        ),
      );
      final title = find.byType(TextField);
      await tester.enterText(title, 'Lunch');
      await tester.pump();
      await tester.tap(find.text('Save Event'));
      await tester.pumpAndSettle();
      expect(find.text(_offline), findsOneWidget);
      expect(_enabled(tester, 'Save Event'), isTrue);

      await tester.tap(find.text('Save Event'));
      await tester.pumpAndSettle();
      expect(find.text(_needsSync), findsOneWidget);
      expect(_enabled(tester, 'Save Event'), isFalse);
      expect(_enabled(tester, 'Edit Details'), isFalse);
      await tester.showKeyboard(title);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(saves, 2);
    },
  );

  testWidgets(
    'the editor stops writing after a partial write and still checks input',
    (tester) async {
      var saves = 0;
      await _show(
        tester,
        Scaffold(
          body: EventEditor(
            initial: _draft(title: 'Lunch'),
            calendars: [_personal],
            zone: tz.getLocation('Europe/Prague'),
            save: (_) async {
              saves++;
              throw const PartialCalendarWrite();
            },
            delete: () async => fail('Deleting must wait for a sync'),
          ),
        ),
      );
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(saves, 1);
      expect(find.text(_storage), findsOneWidget);
      expect(_enabled(tester, 'Done'), isFalse);
      expect(_enabled(tester, 'Delete event'), isFalse);

      Future<void> saveWithKeys() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      final start = find.widgetWithText(TextField, 'Start time');
      await tester.enterText(start, 'xx');
      await saveWithKeys();
      const invalid = 'Check the dates, times and repeat settings.';
      expect(find.text(invalid), findsOneWidget);
      expect(find.text(_storage), findsNothing);
      expect(_enabled(tester, 'Done'), isFalse);

      await tester.enterText(start, '09:00');
      await saveWithKeys();
      expect(find.text(invalid), findsOneWidget);
      expect(saves, 1);
    },
  );

  testWidgets(
    'a calendar that needs a sync blocks creation after other changes',
    (tester) async {
      var creates = 0;
      final visibility = <bool>[];
      await _show(
        tester,
        Scaffold(
          body: CalendarManagement(
            calendars: [_personal],
            create: (_) async {
              creates++;
              throw CalendarError.writeNeedsSync;
            },
            setVisible: (_, visible) async => visibility.add(visible),
          ),
        ),
      );
      final name = find.widgetWithText(TextField, 'New calendar name');
      await tester.enterText(name, 'Trips');
      await tester.pump();
      await tester.tap(find.text('Create Calendar'));
      await tester.pumpAndSettle();
      expect(creates, 1);
      expect(find.text(_needsSync), findsOneWidget);
      expect(tester.widget<TextField>(name).enabled, isFalse);
      expect(_enabled(tester, 'Create Calendar'), isFalse);

      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(visibility, [false]);
      expect(find.text(_needsSync), findsNothing);
      expect(tester.widget<TextField>(name).enabled, isFalse);
      expect(_enabled(tester, 'Create Calendar'), isFalse);
    },
  );

  testWidgets(
    'an uncertain SMTP reply stays uncertain after an unfinished one',
    (tester) async {
      const uncertain =
          'Could not confirm SMTP delivery. Check before sending another reply.';
      final runs = <ReplyDelivery>[];
      ReplyOutcome? outcome;
      await _show(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: OutlinedButton(
              onPressed: () async {
                outcome = await editDialog<ReplyOutcome>(
                  context,
                  ReplyDialog(
                    recipient: 'organizer@example.invalid',
                    initial: ReplyDelivery.smtp,
                    run: (method) async {
                      runs.add(method);
                      if (method == ReplyDelivery.smtp) {
                        throw const SmtpFailure(uncertain: true);
                      }
                      return false;
                    },
                  ),
                );
              },
              child: const Text('Open reply'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open reply'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Send by SMTP'));
      await tester.pumpAndSettle();
      expect(find.text(uncertain), findsOneWidget);

      await _choose(tester, 'Reply delivery', 'Save reply to file');
      await tester.tap(find.widgetWithText(FilledButton, 'Save reply to file'));
      await tester.pumpAndSettle();
      expect(runs, [ReplyDelivery.smtp, ReplyDelivery.file]);
      expect(find.text(uncertain), findsOneWidget);
      await _choose(tester, 'Reply delivery', 'Send by SMTP');
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Send by SMTP'),
            )
            .enabled,
        isFalse,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ReplyDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Close'));
      await tester.pumpAndSettle();
      expect(outcome, ReplyOutcome.uncertain);
    },
  );

  testWidgets('the account form reports login and storage failures', (
    tester,
  ) async {
    final failures = <Object>[
      CalendarError.authentication,
      const FormatException('disk'),
    ];
    await _show(
      tester,
      AccountScreen(connect: (_, _, _) async => throw failures.removeAt(0)),
    );
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'https://example.invalid/');
    await tester.enterText(fields.at(1), 'fixture');
    await tester.enterText(fields.at(2), 'test-only');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    const login = 'The server rejected the login or denied access.';
    expect(find.text(login), findsOneWidget);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text(login), findsNothing);
    expect(find.text(_storage), findsOneWidget);
  });

  testWidgets('settings and default reminders report failed saves', (
    tester,
  ) async {
    await _show(
      tester,
      const CalendarSettingsScreen(),
      save: (_) async => throw const FormatException('disk'),
    );
    expect(find.text(_storage), findsNothing);
    await _choose(tester, 'Language', 'English');
    expect(find.text(_storage), findsOneWidget);

    await _show(
      tester,
      Scaffold(
        body: DefaultRemindersDialog(
          const [],
          const [],
          (_, _) async => throw CalendarError.network,
        ),
      ),
    );
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text(_offline), findsOneWidget);
    expect(_enabled(tester, 'Done'), isTrue);
  });

  testWidgets('a later local failure keeps calendar creation behind a sync', (
    tester,
  ) async {
    var creates = 0;
    await _show(
      tester,
      Scaffold(
        body: CalendarManagement(
          calendars: [_personal],
          create: (_) async {
            creates++;
            throw CalendarError.writeNeedsSync;
          },
          setVisible: (_, _) async => throw CalendarError.storage,
        ),
      ),
    );
    final name = find.widgetWithText(TextField, 'New calendar name');
    await tester.enterText(name, 'Trips');
    await tester.pump();
    await tester.tap(find.text('Create Calendar'));
    await tester.pumpAndSettle();
    expect(find.text(_needsSync), findsOneWidget);

    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(find.text(_storage), findsOneWidget);
    expect(tester.widget<TextField>(name).enabled, isFalse);
    expect(_enabled(tester, 'Create Calendar'), isFalse);
    expect(creates, 1);
  });

  testWidgets('a failed file save keeps an uncertain SMTP reply blocked', (
    tester,
  ) async {
    const uncertain =
        'Could not confirm SMTP delivery. Check before sending another reply.';
    final runs = <ReplyDelivery>[];
    ReplyOutcome? outcome;
    await _show(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: OutlinedButton(
            onPressed: () async {
              outcome = await editDialog<ReplyOutcome>(
                context,
                ReplyDialog(
                  recipient: 'organizer@example.invalid',
                  initial: ReplyDelivery.smtp,
                  run: (method) async {
                    runs.add(method);
                    if (method == ReplyDelivery.smtp) {
                      throw const SmtpFailure(uncertain: true);
                    }
                    throw const FormatException('file could not be saved');
                  },
                ),
              );
            },
            child: const Text('Open reply'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open reply'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Send by SMTP'));
    await tester.pumpAndSettle();
    expect(find.text(uncertain), findsOneWidget);

    await _choose(tester, 'Reply delivery', 'Save reply to file');
    await tester.tap(find.widgetWithText(FilledButton, 'Save reply to file'));
    await tester.pumpAndSettle();
    expect(runs, [ReplyDelivery.smtp, ReplyDelivery.file]);
    expect(find.text(uncertain), findsOneWidget);
    expect(
      find.text('The reply could not be delivered with this method.'),
      findsOneWidget,
    );
    await _choose(tester, 'Reply delivery', 'Send by SMTP');
    expect(_enabled(tester, 'Send by SMTP'), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ReplyDialog), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(outcome, ReplyOutcome.uncertain);
  });
}
