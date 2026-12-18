import 'dart:io';
import 'dart:ui' as ui;

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/reminders.dart';
import 'package:easycalendar/data/account_service.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/platform/desktop.dart';
import 'package:easycalendar/ui/presentation.dart';
import 'package:easycalendar/ui/reminder_card.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/ical_fixtures.dart';
import 'support/medication.dart';

const _shots = String.fromEnvironment('EASYCALENDAR_SCREENSHOTS');
const _font = 'Liberation Sans';
const _fontDir = String.fromEnvironment(
  'EASYCALENDAR_FONT_DIR',
  defaultValue: '/usr/share/fonts/liberation',
);
late tz.Location _zone;
final _now = DateTime.utc(2026, 12, 3, 6);
final _calendar = CalendarInfo(
  href: Uri.parse('https://fixture.invalid/reminders/'),
  name: 'Osobní',
  marker: 'OS',
  readOnly: false,
);

Reminder _reminder(CalendarEvent event) =>
    Reminder(event: event, trigger: _now, alarmIdentity: 'test-alarm');

Reminder _event({
  String title = 'Porada o novém projektu',
  bool birthday = false,
  bool recurring = false,
  bool allDay = false,
  bool participants = false,
  bool readOnly = false,
}) {
  final resource = CalendarResource(
    calendar: _calendar.href,
    href: _calendar.href.resolve(
      '${birthday ? 'birthday' : title.hashCode}.ics',
    ),
    etag: '"fixture"',
    raw: vcalendar(
      vevent('event-$title', [
        'SUMMARY:$title',
        if (birthday) ...[
          'DTSTART;VALUE=DATE:20261203',
          'CATEGORIES:Birthday',
          'X-EASYCALENDAR-BIRTH-YEAR:1986',
        ] else if (allDay) ...[
          'DTSTART;VALUE=DATE:20261203',
        ] else ...[
          'DTSTART:20261203T071500',
          'DURATION:PT45M',
          'LOCATION:Zasedací místnost 2',
          r'DESCRIPTION:Přineste návrh programu.\nProjdeme další kroky.\nTřetí řádek poznámek.\nČtvrtý řádek zůstane ve zdroji.',
        ],
        if (recurring) 'RRULE:FREQ=DAILY;COUNT=3',
        if (participants) 'ATTENDEE:mailto:guest@example.invalid',
      ]),
    ),
  );
  return _reminder(
    EventIndex(
      CalendarSnapshot(
        [
          if (readOnly)
            CalendarInfo(href: _calendar.href, name: _calendar.name)
          else
            _calendar,
        ],
        [resource],
      ),
      _zone,
    ).between(DateTime.utc(2026, 12, 3), DateTime.utc(2026, 12, 4)).single,
  );
}

List<Reminder> _medicationReminders() {
  final change = medicationChange(isoprinosin(contacts: true), czech: true);
  return EventIndex(
        CalendarSnapshot([medicationCalendar], medicationResources(change)),
        _zone,
      )
      .between(DateTime.utc(2026, 12, 3), DateTime.utc(2026, 12, 28))
      .map(_reminder)
      .toList();
}

List<Reminder> _medication() {
  final reminders = _medicationReminders();
  return [
    reminders.firstWhere((reminder) => reminder.isDose),
    reminders.firstWhere((reminder) => !reminder.isDose),
  ];
}

List<Reminder> _doses() => _medicationReminders()
    .where((reminder) => reminder.isDose)
    .take(2)
    .toList();

class _Card {
  _Card({
    List<Reminder> due = const [],
    Reminder? preview,
    bool canUndo = false,
    String language = 'cs',
    bool saving = false,
    bool undoing = false,
    Object? error,
    int maxHeight = 1048,
  }) : state = ValueNotifier(
         ReminderCardState(
           now: _now,
           zone: _zone,
           preferences: CalendarPreferences({'language': language}),
           due: due,
           preview: preview,
           canUndo: canUndo,
           saving: saving,
           undoing: undoing,
           error: error,
           maxHeight: maxHeight,
         ),
       );

  final ValueNotifier<ReminderCardState> state;
  final primary = <Reminder>[];
  final ended = <Reminder>[];
  final dismissed = <Reminder>[];
  final snoozed = <(Reminder, Duration)>[];
  final surfaces = <(bool, int)>[];
  var escaped = 0;
  var undone = 0;

  Future<void> paint(WidgetTester tester, {double points = 12}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(440, 1152);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.resetFocusedViewTestValues);
    addTearDown(state.dispose);
    await tester.pumpWidget(
      ReminderApp(
        desktop: DesktopAppearance(
          family: _font,
          points: points,
          timeLocale: state.value.preferences.language == CalendarLanguage.cs
              ? 'cs_CZ.UTF-8'
              : 'en_GB.UTF-8',
        ),
        state: state,
        onSurfaceChanged: (visible, height) => surfaces.add((visible, height)),
        onPrimary: primary.add,
        onDoneForGood: ended.add,
        onDismiss: dismissed.add,
        onSnooze: (reminder, duration) => snoozed.add((reminder, duration)),
        onEscape: () => escaped++,
        onUndo: () => undone++,
      ),
    );
    await tester.pumpAndSettle();
  }
}

Future<void> _nativeFocus(WidgetTester tester, _Card card, bool focused) async {
  tester.platformDispatcher.onViewFocusChange!(
    ui.ViewFocusEvent(
      viewId: tester.view.viewId,
      state: focused ? ui.ViewFocusState.focused : ui.ViewFocusState.unfocused,
      direction: ui.ViewFocusDirection.undefined,
    ),
  );
  final current = card.state.value;
  card.state.value = ReminderCardState(
    now: current.now,
    zone: current.zone,
    preferences: current.preferences,
    due: current.due,
    preview: current.preview,
    canUndo: current.canUndo,
    saving: current.saving,
    undoing: current.undoing,
    error: current.error,
    focused: focused,
    maxHeight: current.maxHeight,
  );
  await tester.pumpAndSettle();
}

Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool control = false,
  bool shift = false,
}) async {
  if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Future<Uint8List> _capture(
  WidgetTester tester, [
  ui.ImageByteFormat format = ui.ImageByteFormat.rawRgba,
]) async {
  final bytes = await tester.runAsync(() async {
    final image = await tester
        .renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('reminder-surface')),
        )
        .toImage();
    final data = await image.toByteData(format: format);
    image.dispose();
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  });
  return bytes!;
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots.isEmpty) return;
  final png = await _capture(tester, ui.ImageByteFormat.png);
  await tester.runAsync(() async {
    final file = File('$_shots/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(png);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    zones.initializeTimeZones();
    _zone = tz.getLocation('Europe/Prague');
    await initializeDateFormatting();
    final font = FontLoader(_font);
    for (final weight in ['Regular', 'Bold']) {
      font.addFont(
        File('$_fontDir/LiberationSans-$weight.ttf')
            .readAsBytes()
            .then(ByteData.sublistView),
      );
    }
    await font.load();
    final icons = FontLoader('MaterialIcons');
    icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('appearing does not request native focus or accept stray Enter', (
    tester,
  ) async {
    final dose = _medication().first;
    final card = _Card(due: [dose]);
    await card.paint(tester);
    expect(tester.platformDispatcher.testFocusEvents, isEmpty);
    await _press(tester, LogicalKeyboardKey.enter);
    await _press(tester, LogicalKeyboardKey.digit1);
    await _press(tester, LogicalKeyboardKey.delete);
    expect(card.primary, isEmpty);
    expect(card.snoozed, isEmpty);
    expect(card.dismissed, isEmpty);
    expect(tester.platformDispatcher.testFocusEvents, isEmpty);

    await _nativeFocus(tester, card, true);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(card.primary, [dose]);
    await _nativeFocus(tester, card, false);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(card.primary, [dose]);
    expect(tester.platformDispatcher.testFocusEvents, isEmpty);
  });

  testWidgets('one Esc reaches the focused card with its marker tooltip open', (
    tester,
  ) async {
    final card = _Card(due: [_event()]);
    await card.paint(tester);
    await _nativeFocus(tester, card, true);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(CalendarMarker)));
    await tester.pumpAndSettle(const Duration(milliseconds: 600));
    final tooltip = find.text('OS · Osobní');
    expect(tooltip, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(tooltip, findsNothing);
    expect(card.escaped, 1);
  });

  testWidgets(
    'only a selected ordinary writable recurring event can end its series',
    (tester) async {
      final recurring = _event(title: 'Recurring', recurring: true);
      final [dose, call] = _medication();
      final evening = Reminder(
        event: dose.event,
        trigger: _now,
        alarmIdentity: 'evening',
        isEvening: true,
      );
      final ineligible = [
        _event(),
        dose,
        evening,
        _event(recurring: true, birthday: true),
        call,
        _event(title: 'Meeting', recurring: true, participants: true),
        _event(title: 'Read only', recurring: true, readOnly: true),
      ];
      final card = _Card(due: [recurring, ...ineligible]);
      await card.paint(tester);
      final button = find.byKey(const Key('reminder-done-for-good'));
      expect(tester.widget(button), isA<OutlinedButton>());
      await _press(tester, LogicalKeyboardKey.enter, shift: true);
      expect(card.ended, isEmpty);
      await _nativeFocus(tester, card, true);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await _press(tester, LogicalKeyboardKey.enter, shift: true);
      await _press(tester, LogicalKeyboardKey.numpadEnter, shift: true);
      expect(card.ended, [recurring, recurring, recurring]);
      expect(card.primary, isEmpty);
      for (final _ in ineligible) {
        await _press(tester, LogicalKeyboardKey.arrowDown);
        expect(button, findsNothing);
        await _press(tester, LogicalKeyboardKey.enter, shift: true);
      }
      expect(card.ended, hasLength(3));
      expect(card.primary, isEmpty);
    },
  );

  testWidgets('Enter presses the focused card button', (tester) async {
    final recurring = _event(title: 'Recurring', recurring: true);
    final card = _Card(due: [recurring]);
    await card.paint(tester);
    await _nativeFocus(tester, card, true);
    final button = find.byKey(const Key('reminder-done-for-good'));
    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
    ]) {
      Focus.of(
        tester.element(
          find.descendant(of: button, matching: find.byType(Text)),
        ),
      ).requestFocus();
      await tester.pump();
      await _press(tester, key);
    }
    expect(card.ended, [recurring, recurring]);
    expect(card.primary, isEmpty);
  });

  for (final (error, message) in [
    (const EventMissing(), 'Another client removed this event.'),
    (
      const ResourceConflict(),
      'Another client changed this event. Check it and try again.',
    ),
    (
      const UnsupportedEventEdit(),
      'EasyCalendar cannot safely apply this change to this event.',
    ),
    (
      CalendarError.network,
      'The server is unavailable. Changes need a connection.',
    ),
    (
      CalendarError.writeNeedsSync,
      'The server may have saved part or all of the change. Sync to check the result.',
    ),
    (StateError('fixture'), 'The change could not be saved. Try again.'),
  ]) {
    testWidgets('a series write error shows ${error.runtimeType}', (
      tester,
    ) async {
      final card = _Card(
        language: 'en',
        due: [_event(recurring: true)],
        error: ReminderSeriesWriteError(error),
      );
      await card.paint(tester);
      expect(find.text(message), findsOneWidget);
    });
  }

  for (final (language, title, action) in [
    ('cs', 'Vyzvednout léky', 'Hotovo, už nepřipomínat'),
    ('en', 'Pick up medicine', "Done, don't remind again"),
  ]) {
    for (final points in [12.0, 18.0]) {
      testWidgets(
        'ending a recurring event fits at ${points.toInt()} pt in $language',
        (tester) async {
          final card = _Card(
            due: [_event(title: title, recurring: true, allDay: true)],
            language: language,
          );
          await card.paint(tester, points: points);
          final bounds = tester.getRect(
            find.byKey(const Key('reminder-surface')),
          );
          final button = tester.getRect(
            find.byKey(const Key('reminder-done-for-good')),
          );
          expect(bounds.width, 440);
          expect(button.left, greaterThan(bounds.left));
          expect(button.right, lessThan(bounds.right));
          expect(find.text('$action (Shift+Enter)'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await _shot(
            tester,
            'reminder-done-for-good-$language-${points.toInt()}pt',
          );
        },
      );
    }
  }

  for (final (language, title, relativeTime, done, doseTitle) in [
    ('cs', 'Připomenutí léku', 'Dnes, 07:00–07:30', 'Hotovo', 'Čas na lék'),
    (
      'en',
      'Medicine reminder',
      'Today, 07:00–07:30',
      'Done',
      'Time for medicine',
    ),
  ]) {
    testWidgets('evening reminder uses generic actions and text in $language', (
      tester,
    ) async {
      final plan = isoprinosin(
        contacts: true,
        eveningReminderTime: defaultEveningReminderTime,
      );
      final change = medicationChange(
        plan,
        czech: language == 'cs',
        id: 'evening-card',
      );
      final reminders = scheduleReminders(
        CalendarSnapshot([medicationCalendar], medicationResources(change)),
        _zone,
        from: _now.subtract(const Duration(hours: 12)),
        until: _now.add(const Duration(minutes: 1)),
      );
      final evening = reminders.firstWhere((reminder) => reminder.isEvening);
      final dose = reminders.singleWhere(
        (reminder) =>
            reminder.isDose && reminder.event.start == evening.event.start,
      );
      final card = _Card(due: [evening, dose], language: language);
      await card.paint(tester, points: 18);
      await _nativeFocus(tester, card, true);
      expect(find.text(title), findsOneWidget);
      expect(find.text(relativeTime), findsNWidgets(2));
      expect(find.text(doseTitle), findsOneWidget);
      expect(find.textContaining(done), findsOneWidget);
      expect(find.byKey(const Key('reminder-dismiss')), findsNothing);
      await _shot(tester, 'evening-and-dose-$language-18');
      await _press(tester, LogicalKeyboardKey.delete);
      expect(card.dismissed, isEmpty);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(card.primary, [evening]);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(find.byKey(const Key('reminder-dismiss')), findsOneWidget);
      await _shot(tester, 'dose-selected-$language-18');
    });
  }

  testWidgets('keyboard selects reminders and routes each action once', (
    tester,
  ) async {
    final event = _event();
    final dose = _medication().first;
    final card = _Card(due: [event, dose], canUndo: true);
    await card.paint(tester);
    await _nativeFocus(tester, card, true);
    await _press(tester, LogicalKeyboardKey.delete);
    expect(card.dismissed, isEmpty);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.enter);
    await _press(tester, LogicalKeyboardKey.delete);
    expect(card.primary, [dose]);
    expect(card.dismissed, [dose]);
    for (final key in [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
    ]) {
      await _press(tester, key);
    }
    expect(card.snoozed.map((entry) => entry.$1), everyElement(dose));
    expect(card.snoozed.map((entry) => entry.$2.inMinutes), [5, 15, 30, 60]);
    await _press(tester, LogicalKeyboardKey.numpad3);
    expect(card.snoozed.last, (dose, const Duration(minutes: 30)));
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.numpadEnter);
    expect(card.primary, [dose, event]);
    await _press(tester, LogicalKeyboardKey.keyZ, control: true);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(card.undone, 1);
    expect(card.escaped, 1);
  });

  testWidgets('a list marks the chosen dose and names its time', (
    tester,
  ) async {
    final doses = _doses();
    final card = _Card(due: doses);
    await card.paint(tester);
    final chosen = find.byIcon(Icons.radio_button_checked);
    final other = find.byIcon(Icons.radio_button_unchecked);
    expect(tester.getTopLeft(chosen).dy, lessThan(tester.getTopLeft(other).dy));
    expect(find.text('Vybrat kliknutím nebo ↑ ↓'), findsOneWidget);
    expect(
      find.text('Zavřít dávku 07:00 bez záznamu (Delete)'),
      findsOneWidget,
    );

    await tester.tap(other);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(chosen).dy,
      greaterThan(tester.getTopLeft(other).dy),
    );
    expect(find.text('Dávka 12:00 vzata (Enter)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('reminder-primary')));
    await tester.tap(find.byKey(const Key('reminder-dismiss')));
    await tester.pumpAndSettle();
    expect(card.primary, [doses.last]);
    expect(card.dismissed, [doses.last]);

    card.state.value = ReminderCardState(
      now: _now,
      zone: _zone,
      preferences: card.state.value.preferences,
      due: [doses.first],
    );
    await tester.pumpAndSettle();
    expect(chosen, findsNothing);
    expect(find.text('Zavřít dávku bez záznamu (Delete)'), findsOneWidget);
  });

  testWidgets('a replaced choice scrolls into view', (tester) async {
    final due = List.generate(6, (index) => _event(title: 'Porada $index'));
    final chosen = find.byIcon(Icons.radio_button_checked).hitTestable();
    final card = _Card(due: due, maxHeight: 672);
    await card.paint(tester, points: 18);
    await _nativeFocus(tester, card, true);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(chosen, findsOneWidget);
    card.state.value = ReminderCardState(
      now: _now,
      zone: _zone,
      preferences: card.state.value.preferences,
      due: due.sublist(0, 5),
      focused: true,
      maxHeight: 672,
    );
    await tester.pumpAndSettle();
    expect(chosen, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(card.primary, [due.first]);
  });

  testWidgets('arrows keep the marker of a tall row in view', (tester) async {
    final long = _event(
      title:
          'Čtvrtletní plánování s týmy designu, vývoje a podpory zákazníků: '
          'stav, otevřená rozhodnutí a další kroky na příští čtvrtletí',
    );
    final card = _Card(due: [_event(), long], canUndo: true, maxHeight: 672);
    await card.paint(tester, points: 18);
    await _nativeFocus(tester, card, true);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      find.byIcon(Icons.radio_button_checked).hitTestable(),
      findsOneWidget,
    );
    await _press(tester, LogicalKeyboardKey.enter);
    expect(card.primary, [long]);
  });

  testWidgets('preview is read only and due reminders take precedence', (
    tester,
  ) async {
    final event = _event();
    final dose = _medication().first;
    final card = _Card(preview: dose, canUndo: true);
    await card.paint(tester);
    expect(find.text('Příští připomínka'), findsOneWidget);
    expect(find.byKey(const Key('reminder-primary')), findsNothing);
    expect(find.byKey(const Key('reminder-undo')), findsNothing);
    await _nativeFocus(tester, card, true);
    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.delete,
    ]) {
      await _press(tester, key);
    }
    await _press(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(card.primary, isEmpty);
    expect(card.dismissed, isEmpty);
    expect(card.snoozed, isEmpty);
    expect(card.undone, 0);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(card.escaped, 1);
    card.state.value = ReminderCardState(
      now: _now,
      zone: _zone,
      due: [event],
      preview: dose,
      focused: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('Příští připomínka'), findsNothing);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(card.primary, [event]);
  });

  testWidgets('held Enter cannot activate the next reminder', (tester) async {
    final dose = _medication().first;
    final card = _Card(due: [dose]);
    await card.paint(tester);
    await _nativeFocus(tester, card, true);
    await _press(tester, LogicalKeyboardKey.tab);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(card.primary, [dose]);
    card.state.value = ReminderCardState(
      now: _now,
      zone: _zone,
      due: [_event()],
      focused: true,
    );
    await tester.pumpAndSettle();
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(card.primary, [dose]);
  });

  testWidgets('a short monitor caps height and keeps actions usable', (
    tester,
  ) async {
    final reminders = List.generate(
      8,
      (index) => _event(title: 'Porada $index'),
    );
    final card = _Card(due: reminders, maxHeight: 672);
    await card.paint(tester, points: 18);
    tester.view.physicalSize = const Size(440, 672);
    await tester.pumpAndSettle();
    await _nativeFocus(tester, card, true);
    for (var index = 0; index < reminders.length; index++) {
      await _press(tester, LogicalKeyboardKey.enter);
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(card.primary, reminders);
    expect(card.surfaces.last, (true, 672));
    expect(tester.takeException(), isNull);
  });

  testWidgets('hovering a clipped row leaves the actions unpainted', (
    tester,
  ) async {
    final card = _Card(
      due: List.generate(4, (index) => _event(title: 'Porada $index')),
      maxHeight: 470,
    );
    await card.paint(tester);
    final surface = tester.getRect(find.byKey(const Key('reminder-surface')));
    final below =
        (tester.getRect(find.byType(SingleChildScrollView)).bottom -
                surface.top)
            .ceil();
    Future<List<int>> actions() async =>
        (await _capture(tester)).sublist(below * surface.width.toInt() * 4);

    final idle = await actions();
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset(20, surface.top + below - 3));
    addTearDown(mouse.removePointer);
    await tester.pumpAndSettle();
    expect(await actions(), idle);
  });

  testWidgets('display metrics do not shrink the card', (tester) async {
    final card = _Card(due: [_medication().first], maxHeight: 868);
    await card.paint(tester, points: 18);
    final natural = card.surfaces.last.$2;
    // GTK reports a 3200×1800 monitor at scale 2 as 1600×900.
    tester.view.devicePixelRatio = 2;
    tester.view.display.size = const Size(1600, 900);
    addTearDown(tester.view.display.resetSize);
    await tester.pumpAndSettle();
    expect(natural, greaterThan(900 / 2 - 48));
    expect(card.surfaces.last, (true, natural));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'background saving keeps remaining reminders actionable without shifting buttons',
    (tester) async {
      final dose = _medication().first;
      final event = _event();
      final card = _Card(
        due: [dose, event],
        canUndo: true,
        saving: true,
        error: const ResourceConflict(),
      );
      await card.paint(tester, points: 18);
      await _nativeFocus(tester, card, true);
      final primaryRect = tester.getRect(
        find.byKey(const Key('reminder-primary')),
      );
      expect(find.text('Ukládání…'), findsOneWidget);
      expect(
        find.text('Změnu se nepodařilo uložit. Zkuste to znovu.'),
        findsOneWidget,
      );
      expect(tester.binding.hasScheduledFrame, isFalse);

      await _press(tester, LogicalKeyboardKey.arrowDown);
      await _press(tester, LogicalKeyboardKey.enter);
      await _press(tester, LogicalKeyboardKey.digit1);
      await _press(tester, LogicalKeyboardKey.arrowUp);
      await _press(tester, LogicalKeyboardKey.delete);
      await _press(tester, LogicalKeyboardKey.keyZ, control: true);
      await _press(tester, LogicalKeyboardKey.escape);
      await tester.tap(find.byKey(const Key('reminder-primary')));
      await tester.pumpAndSettle();
      expect(card.primary, [event, dose]);
      expect(card.snoozed, [(event, const Duration(minutes: 5))]);
      expect(card.dismissed, [dose]);
      expect(card.undone, 1);
      expect(card.escaped, 1);

      card.state.value = ReminderCardState(
        now: _now,
        zone: _zone,
        preferences: card.state.value.preferences,
        due: [dose, event],
        canUndo: true,
        saving: false,
        error: const ResourceConflict(),
        focused: true,
      );
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(const Key('reminder-primary'))),
        primaryRect,
      );
      expect(find.text('Ukládání…'), findsNothing);
    },
  );

  testWidgets(
    'in-flight undo prevents duplicate undo while leaving other actions enabled',
    (tester) async {
      final event = _event();
      final card = _Card(
        due: [event],
        canUndo: true,
        saving: true,
        undoing: true,
      );
      await card.paint(tester);
      await _nativeFocus(tester, card, true);
      await _press(tester, LogicalKeyboardKey.keyZ, control: true);
      await tester.tap(find.byKey(const Key('reminder-undo')));
      await tester.pumpAndSettle();
      expect(card.undone, 0);

      await _press(tester, LogicalKeyboardKey.enter);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(card.primary, [event]);
      expect(card.escaped, 1);
      expect(find.text('Ukládání…'), findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isFalse);
    },
  );

  testWidgets('saving keeps an empty card visible until cleared or closed', (
    tester,
  ) async {
    final card = _Card(saving: true, canUndo: true);
    await card.paint(tester);
    await _nativeFocus(tester, card, true);
    final undoRect = tester.getRect(find.byKey(const Key('reminder-undo')));
    expect(find.text('Ukládání…'), findsOneWidget);
    expect(find.text('Poslední akce'), findsNothing);
    expect(card.surfaces.last.$1, isTrue);

    await _press(tester, LogicalKeyboardKey.keyZ, control: true);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(card.undone, 1);
    expect(card.escaped, 1);

    card.state.value = ReminderCardState(
      now: _now,
      zone: _zone,
      preferences: card.state.value.preferences,
      saving: false,
      canUndo: true,
      focused: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('Ukládání…'), findsNothing);
    expect(find.text('Poslední akce'), findsOneWidget);
    expect(tester.getRect(find.byKey(const Key('reminder-undo'))), undoRect);

    card.state.value = ReminderCardState(
      now: _now,
      zone: _zone,
      preferences: card.state.value.preferences,
      saving: true,
      canUndo: false,
      focused: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('Ukládání…'), findsOneWidget);
    expect(find.byKey(const Key('reminder-undo')), findsNothing);
    expect(card.surfaces.last.$1, isTrue);

    card.state.value = ReminderCardState(
      now: _now,
      zone: _zone,
      preferences: card.state.value.preferences,
    );
    await tester.pumpAndSettle();
    expect(card.surfaces.last, (false, 1));
  });

  testWidgets('a future dose explains when it can be recorded', (tester) async {
    final card = _Card(
      due: [_medication().first],
      error: MedicationDoseProblem.futureDay,
    );
    await card.paint(tester);
    expect(
      find.text(
        'Jako vzatou lze zaznamenat dnešní nebo dřívější dávku v časovém pásmu plánu.',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'natural height shrinks and grows independently of native window height',
    (tester) async {
      final event = _event();
      final card = _Card(
        due: [
          event,
          _event(title: 'Druhá porada'),
        ],
      );
      await card.paint(tester);
      final tall = card.surfaces.last.$2;
      tester.view.physicalSize = Size(440, tall.toDouble());
      await tester.pumpAndSettle();
      card.state.value = ReminderCardState(
        now: _now,
        zone: _zone,
        due: [event],
      );
      await tester.pumpAndSettle();
      final single = card.surfaces.last.$2;
      expect(single, lessThan(tall));
      tester.view.physicalSize = Size(440, single.toDouble());
      await tester.pumpAndSettle();
      expect(card.surfaces.last.$2, single);

      card.state.value = ReminderCardState(
        now: _now,
        zone: _zone,
        canUndo: true,
      );
      await tester.pumpAndSettle();
      final strip = card.surfaces.last.$2;
      expect(strip, lessThan(single));
      tester.view.physicalSize = Size(440, strip.toDouble());
      await tester.pumpAndSettle();
      card.state.value = ReminderCardState(
        now: _now,
        zone: _zone,
        due: [event],
      );
      await tester.pumpAndSettle();
      expect(card.surfaces.last.$2, single);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('undo strip remains until service clears it and can be closed', (
    tester,
  ) async {
    final card = _Card(canUndo: true);
    await card.paint(tester);
    await _nativeFocus(tester, card, true);
    await _press(tester, LogicalKeyboardKey.keyZ, control: true);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(card.undone, 1);
    expect(card.escaped, 1);
    expect(find.byKey(const Key('reminder-primary')), findsNothing);
    card.state.value = ReminderCardState(now: _now, zone: _zone);
    await tester.pumpAndSettle();
    expect(card.surfaces.last, (false, 1));
    expect(find.byKey(const Key('reminder-surface')), findsNothing);
    await _press(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(card.undone, 1);
  });

  for (final language in ['cs', 'en']) {
    for (final points in [12.0, 18.0]) {
      for (final kind in [
        'event',
        'several',
        'doses',
        'dose',
        'birthday',
        'call',
        'preview',
        'undo',
        'focus',
      ]) {
        testWidgets('$kind card $language at ${points.toInt()} pt', (
          tester,
        ) async {
          final event = _event();
          final medication = _medication();
          final card = _Card(
            language: language,
            due: switch (kind) {
              'event' || 'focus' => [event],
              'several' => [
                event,
                medication.first,
                _event(title: 'Petr', birthday: true),
              ],
              'doses' => _doses(),
              'dose' => [medication.first],
              'birthday' => [_event(title: 'Petr', birthday: true)],
              'call' => [medication.last],
              _ => [],
            },
            preview: kind == 'preview' ? event : null,
            canUndo: kind == 'undo',
          );
          await card.paint(tester, points: points);
          if (kind == 'focus') {
            await _nativeFocus(tester, card, true);
            await _press(tester, LogicalKeyboardKey.tab);
            expect(
              find.descendant(
                of: find.byKey(const Key('reminder-primary')),
                matching: find.byType(FocusOutline),
              ),
              findsOneWidget,
            );
          }
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byKey(const Key('reminder-surface'))).width,
            440,
          );
          expect(card.surfaces.last.$1, isTrue);
          final primary = switch ((kind, language)) {
            ('dose', 'cs') => 'Vzato (Enter)',
            ('dose', _) => 'Taken (Enter)',
            ('doses', 'cs') => 'Dávka 07:00 vzata (Enter)',
            ('doses', _) => '07:00 dose taken (Enter)',
            _ => null,
          };
          if (primary != null) expect(find.text(primary), findsOneWidget);
          if (kind == 'birthday') {
            expect(find.text('Petr'), findsOneWidget);
            expect(find.textContaining('40'), findsOneWidget);
          }
          await _shot(tester, 'reminder-$kind-$language-${points.toInt()}pt');
        });
      }
    }
  }
}
