import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/reply_mail.dart';
import 'package:easycalendar/data/smtp_credentials.dart';
import 'package:easycalendar/ui/invitation_dialog.dart';
import 'package:easycalendar/ui/event_reminders.dart';
import 'package:easycalendar/core/calendar_preferences.dart';
import 'package:easycalendar/platform/desktop.dart';
import 'package:easycalendar/platform/desktop_window.dart';
import 'package:easycalendar/ui/presentation.dart';
import 'package:easycalendar/ui/settings_screen.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/medication_edit.dart';
import 'package:easycalendar/core/medication_metadata.dart';
import 'package:easycalendar/core/medication_plan.dart';
import 'package:easycalendar/core/medication_text.dart';
import 'package:easycalendar/main.dart';
import 'package:easycalendar/ui/account_screen.dart';
import 'package:easycalendar/ui/calendar_screen.dart';
import 'package:easycalendar/ui/calendar_views.dart';
import 'package:easycalendar/ui/calendar_management.dart';
import 'package:easycalendar/ui/calendar_file_dialog.dart';
import 'package:easycalendar/ui/invitation_settings.dart';
import 'package:easycalendar/ui/event_popover.dart';
import 'package:easycalendar/ui/event_editor.dart';
import 'package:easycalendar/ui/medication_form.dart';
import 'package:easycalendar/data/account_service.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;
import 'package:window_manager/window_manager.dart';

import 'support/gtk_keys.dart';
import 'support/ical_fixtures.dart';
import 'support/invitations.dart' show sample, identities;
import 'support/medication.dart';

const _shots = String.fromEnvironment('EASYCALENDAR_SCREENSHOTS');
const _fontName = 'Liberation Sans';
const _fontDir = String.fromEnvironment(
  'EASYCALENDAR_FONT_DIR',
  defaultValue: '/usr/share/fonts/liberation',
);
final _frame = GlobalKey();
final _now = DateTime.utc(2026, 9, 16, 9, 20);
final _local = Uri.parse('http://127.0.0.1:18142/easycalendar/');

CalendarSnapshot _monthFeedback({bool many = false}) {
  final calendar = CalendarInfo(
    href: _local.resolve('personal/'),
    name: 'Kalendář',
    readOnly: false,
  );
  final events = <List<String>>[
    vevent('kombucha', [
      'SUMMARY:Kombucha',
      'DTSTART;VALUE=DATE:20261030',
      'RRULE:FREQ=WEEKLY;COUNT=6',
    ]),
    vevent('servis', ['SUMMARY:Servis vozidla', 'DTSTART:20261030T110000']),
    vevent('dokumenty', [
      'SUMMARY:Doručování dokumentů',
      'DTSTART:20261027T163000',
    ]),
    vevent('svatek', [
      'SUMMARY:Den boje za svobodu',
      'DTSTART;VALUE=DATE:20261028',
    ]),
    vevent('skulky', [
      'SUMMARY:Skulkyho narozeniny',
      'DTSTART;VALUE=DATE:20261112',
    ]),
    vevent('tankovani', ['SUMMARY:Tankování', 'DTSTART:20261130T134500']),
    vevent('prosinec', [
      'SUMMARY:Prosincová schůzka',
      'DTSTART:20261207T100000',
      'RRULE:FREQ=WEEKLY;COUNT=4',
    ]),
    if (many) ...[
      vevent('odpoledne', [
        'SUMMARY:Odpolední schůzka',
        'DTSTART:20261030T150000',
      ]),
      vevent('predani', ['SUMMARY:Předání klíčů', 'DTSTART:20261029T100000']),
      vevent('sobota', ['SUMMARY:Sobotní běh', 'DTSTART:20261031T100000']),
      vevent('vzdelavani', ['SUMMARY:Volno', 'DTSTART;VALUE=DATE:20261030']),
      vevent('brzka', [
        'SUMMARY:Brzká porada',
        'DTSTART:20261023T070000',
        'RRULE:FREQ=WEEKLY;COUNT=2',
      ]),
      [
        ...vevent('porada', [
          'SUMMARY:Porada',
          'DTSTART:20261027T083000',
          'RRULE:FREQ=WEEKLY;COUNT=3',
        ]),
        ...vevent('porada', [
          'SUMMARY:Přesunutá porada',
          'RECURRENCE-ID:20261027T083000',
          'DTSTART:20261030T080000',
        ]),
      ],
      vevent('vyuka', [
        'SUMMARY:Výuka',
        'DTSTART;VALUE=DATE:20261022',
        'DTEND;VALUE=DATE:20261025',
        'RRULE:FREQ=WEEKLY;COUNT=2',
      ]),
    ],
  ];
  return CalendarSnapshot(
    [calendar],
    [
      for (final (index, event) in events.indexed)
        CalendarResource(
          calendar: calendar.href,
          href: calendar.href.resolve('feedback-$index.ics'),
          etag: '"$index"',
          raw: vcalendar(event),
        ),
    ],
  );
}

CalendarSnapshot _phase6bSample({bool crowdedToday = false}) {
  final sample = _monthFeedback();
  final work = CalendarInfo(
    href: _local.resolve('work/'),
    name: 'Práce a pravidelné porady',
  );
  final family = CalendarInfo(
    href: _local.resolve('family/'),
    name: 'Rodina a společné události',
  );
  return CalendarSnapshot(
    [
      ...sample.calendars,
      work,
      family,
      CalendarInfo(
        href: _local.resolve('hidden/'),
        name: 'Hidden',
        visible: false,
      ),
      CalendarInfo(
        href: _local.resolve('unavailable/'),
        name: 'Unavailable',
        available: false,
      ),
    ],
    [
      ...sample.resources,
      CalendarResource(
        calendar: work.href,
        href: work.href.resolve('today.ics'),
        etag: '"today"',
        raw: vcalendar(
          vevent('work-today', [
            'SUMMARY:Porada',
            'DTSTART;VALUE=DATE:20261130',
          ]),
        ),
      ),
      if (crowdedToday)
        CalendarResource(
          calendar: family.href,
          href: family.href.resolve('today.ics'),
          etag: '"family-today"',
          raw: vcalendar(
            vevent('family-today', [
              'SUMMARY:Oběd',
              'DTSTART;VALUE=DATE:20261130',
            ]),
          ),
        ),
    ],
  );
}

CalendarSnapshot _sample() {
  final personal = CalendarInfo(
    href: _local.resolve('personal/'),
    name: 'Osobní',
    color: '#536eaf',
    readOnly: false,
  );
  final work = CalendarInfo(
    href: _local.resolve('work/'),
    name: 'Práce',
    color: '#bc532f',
    readOnly: false,
  );
  final family = CalendarInfo(
    href: _local.resolve('family/'),
    name: 'Rodina',
    color: '#357b57',
  );
  final calendars = [personal, work, family];
  final data = <(CalendarInfo, String, List<String>)>[
    (
      personal,
      'Výměna knih v knihovně',
      ['DTSTART:20260902T163000', 'DURATION:PT1H'],
    ),
    (
      work,
      'Týdenní porada',
      [
        'DTSTART:20260901T090000',
        'DURATION:PT35M',
        'RRULE:FREQ=WEEKLY;COUNT=5',
      ],
    ),
    (
      family,
      'Výlet na Vysočinu',
      ['DTSTART;VALUE=DATE:20260904', 'DTEND;VALUE=DATE:20260907'],
    ),
    (
      personal,
      'Kontrola u zubaře',
      ['DTSTART:20260908T103000', 'DURATION:PT40M'],
    ),
    (family, 'Babiččiny narozeniny', ['DTSTART;VALUE=DATE:20260910']),
    (work, 'Příprava podkladů', ['DTSTART:20260911T143000', 'DURATION:PT1H']),
    (
      personal,
      'Jóga',
      ['DTSTART:20260914T180000', 'DURATION:PT1H', 'RRULE:FREQ=WEEKLY;COUNT=6'],
    ),
    (
      work,
      'Školení v Brně',
      ['DTSTART;VALUE=DATE:20260916', 'DTEND;VALUE=DATE:20260919'],
    ),
    (
      family,
      'Návštěva z Olomouce',
      ['DTSTART;VALUE=DATE:20260917', 'DTEND;VALUE=DATE:20260921'],
    ),
    (
      work,
      'Plánování sprintu',
      ['DTSTART:20260916T090000', 'DTEND:20260916T103000'],
    ),
    (
      personal,
      'Předání klíčů',
      ['DTSTART:20260916T093000', 'DTEND:20260916T101500'],
    ),
    (work, 'Hovor s dodavatelem', ['DTSTART:20260916T110000', 'DURATION:PT1H']),
    (personal, 'Oběd s Martinou', ['DTSTART:20260916T123000', 'DURATION:PT1H']),
    (personal, 'Oprava kola', ['DTSTART:20260916T160000', 'DURATION:PT40M']),
    (family, 'Třídní schůzka', ['DTSTART:20260916T175000', 'DURATION:PT70M']),
    (
      work,
      'Konzultace k rozpočtu',
      [
        'DTSTART:20260917T140000',
        'DTEND:20260917T150000',
        'LOCATION:Zasedací místnost B',
        r'DESCRIPTION:Projít rozpočet na podzim a potvrdit termín uzávěrky.\nPřinést podklady od účetní.',
      ],
    ),
    (
      personal,
      'Vyzvednout balík',
      ['DTSTART:20260918T123000', 'DURATION:PT30M'],
    ),
    (family, 'Farmářské trhy', ['DTSTART:20260919T100000', 'DURATION:PT1H']),
    (
      personal,
      'Koncert v Rudolfinu',
      ['DTSTART:20260924T193000', 'DURATION:PT2H'],
    ),
    (work, 'Uzávěrka', ['DTSTART;VALUE=DATE:20260925']),
    (work, 'Kontrola kola', ['DTSTART;VALUE=DATE:20261130']),
    (
      personal,
      'Porada o rozpočtu',
      ['DTSTART:20261203T103000', 'DURATION:PT1H'],
    ),
    (family, 'Návštěva babičky', ['DTSTART;VALUE=DATE:20261205']),
    (family, 'Den české státnosti', ['DTSTART;VALUE=DATE:20260928']),
    (
      personal,
      'Prohlídka hvězdárny',
      ['DTSTART:20261008T190000', 'DURATION:PT90M', 'LOCATION:Petřín'],
    ),
  ];
  return CalendarSnapshot(calendars, [
    for (final (i, (calendar, title, fields)) in data.indexed)
      CalendarResource(
        calendar: calendar.href,
        href: calendar.href.resolve('$i.ics'),
        etag: '"$i"',
        raw: vcalendar(vevent('sample-$i', ['SUMMARY:$title', ...fields])),
      ),
  ]);
}

Future<void> _size(
  WidgetTester tester, [
  Size size = const Size(1440, 1020),
]) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

class _WindowChannel {
  _WindowChannel() {
    _messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'isMaximized':
          return maximized;
        case 'isFullScreen':
          return fullScreen;
        case 'maximize':
          maximized = true;
          await emit('maximize');
        case 'unmaximize':
          maximized = false;
          await emit('unmaximize');
        case 'close':
          await emit('close');
      }
      return null;
    });
    addTearDown(() => _messenger.setMockMethodCallHandler(_channel, null));
  }

  static const _channel = MethodChannel('window_manager');
  static const _codec = StandardMethodCodec();
  final _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  bool maximized = false;
  bool fullScreen = false;

  int count(String method) =>
      calls.where((call) => call.method == method).length;

  Future<void> emit(String eventName) => _messenger.handlePlatformMessage(
    _channel.name,
    _codec.encodeMethodCall(MethodCall('onEvent', {'eventName': eventName})),
    null,
  );
}

Future<void> _paint(
  WidgetTester tester,
  Widget child, {
  String font = _fontName,
  Locale? locale = const Locale('cs'),
  DesktopAppearance desktop = const DesktopAppearance(),
  ValueNotifier<CalendarPreferences>? preferences,
  Future<void> Function(Map<String, String>)? savePreferences,
  DesktopWindow? window,
}) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: _frame,
      child: EasyCalendarApp(
        home: child,
        font: font,
        locale: locale,
        desktop: desktop,
        preferences: preferences,
        savePreferences: savePreferences,
        window: window,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> Function(Map<String, String>) _storeIn(
  ValueNotifier<CalendarPreferences> prefs, [
  List<Map<String, String>>? saved,
]) => (changes) async {
  saved?.add(changes);
  prefs.value = CalendarPreferences({...prefs.value.values, ...changes});
};

Future<String> _doseScreenshotFont(WidgetTester tester) async {
  const path = String.fromEnvironment('EASYCALENDAR_VZATO_FONT');
  if (path.isEmpty) return _fontName;
  const family = 'Dose screenshot';
  await tester.runAsync(() async {
    final bytes = await File(path).readAsBytes();
    await (FontLoader(
      family,
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  });
  return family;
}

Future<void> _shot(WidgetTester tester, String name, {Finder? crop}) async {
  if (_shots.isEmpty) return;
  final bounds = crop == null ? null : tester.getRect(crop);
  await tester.runAsync(() async {
    final render =
        _frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final original = await render.toImage();
    var image = original;
    if (bounds != null) {
      final recorder = ui.PictureRecorder();
      ui.Canvas(
        recorder,
      ).drawImageRect(original, bounds, Offset.zero & bounds.size, ui.Paint());
      final picture = recorder.endRecording();
      image = await picture.toImage(
        bounds.width.round(),
        bounds.height.round(),
      );
      picture.dispose();
    }
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_shots/$name.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    if (image != original) image.dispose();
    original.dispose();
  });
}

Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  LogicalKeyboardKey? modifier,
}) async {
  if (modifier != null) await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  if (modifier != null) await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

Future<void> _hold(WidgetTester tester, Finder target) async {
  final finger = await tester.startGesture(tester.getCenter(target));
  await tester.pump(const Duration(milliseconds: 800));
  await finger.up();
  await tester.pumpAndSettle();
}

Future<void> _wheel(
  WidgetTester tester,
  Offset point,
  double delta, {
  bool zoom = false,
}) async {
  if (zoom) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendEventToBinding(
    PointerScrollEvent(
      position: point,
      scrollDelta: Offset(0, delta),
      kind: PointerDeviceKind.mouse,
    ),
  );
  if (zoom) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late tz.Location prague;
  setUpAll(() async {
    await initializeDateFormatting();
    zones.initializeTimeZones();
    prague = tz.getLocation('Europe/Prague');
    final font = FontLoader(_fontName);
    for (final weight in ['Regular', 'Bold']) {
      font.addFont(
        File('$_fontDir/LiberationSans-$weight.ttf')
            .readAsBytes()
            .then((bytes) => ByteData.sublistView(bytes)),
      );
    }
    await font.load();
    final icons = FontLoader('MaterialIcons');
    icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  CalendarScreen screen({
    VoidCallback? sync,
    void Function(Uri, bool)? toggle,
    CalendarEditing? editing,
    GlobalKey<CalendarScreenState>? key,
    DateTime? now,
    CalendarSnapshot? sample,
    Future<CalendarInfo> Function(String)? createCalendar,
    Future<void> Function(Uri, bool)? setCalendarVisibility,
    SyncStatus status = SyncStatus.done,
    String? statusDetail,
    List<PendingMedicationWrite> pendingMedicationWrites = const [],
  }) {
    final snapshot = sample ?? _sample();
    return CalendarScreen(
      key: key,
      editing: editing,
      index: EventIndex(snapshot, prague),
      calendars: snapshot.calendars,
      sync: sync ?? () {},
      toggleCalendar: toggle ?? (_, _) {},
      openAccount: () {},
      now: () => now ?? _now,
      createCalendar: createCalendar,
      setCalendarVisibility: setCalendarVisibility,
      status: status,
      statusDetail: statusDetail,
      pendingMedicationWrites: pendingMedicationWrites,
    );
  }

  const feedbackDesktop = DesktopAppearance(
    family: _fontName,
    points: 18,
    timeLocale: 'cs_CZ.UTF-8',
    firstWeekday: DateTime.monday,
  );
  const linux = TargetPlatformVariant({TargetPlatform.linux});
  final leadingWeek = DateTime.utc(2026, 10, 26);
  final lastWeek = DateTime.utc(2026, 11, 30);
  Finder row(DateTime first) => find.byKey(ValueKey(first));
  Finder grid(Type view) => find.descendant(
    of: find.byType(view),
    matching: find.byType(SingleChildScrollView),
  );
  ScrollPosition position(WidgetTester tester, Type view) =>
      tester.widget<SingleChildScrollView>(grid(view)).controller!.position;
  Finder chip(String title) => find.byWidgetPredicate(
    (widget) => widget is EventChip && widget.event.title == title,
  );
  Finder monthTitleLines(String title) => find.descendant(
    of: chip(title),
    matching: find.byWidgetPredicate(
      (widget) => widget is Text && widget.style?.fontWeight == FontWeight.w600,
    ),
  );
  List<String> monthTitle(WidgetTester tester, String title) => [
    for (final line in tester.widgetList<Text>(monthTitleLines(title)))
      line.data!,
  ];
  Finder hourTick(String time) => find.byWidgetPredicate(
    (widget) =>
        widget is Text && widget.data == time && widget.style?.fontSize == 12,
  );
  Future<void> selectView(WidgetTester tester, LogicalKeyboardKey key) =>
      _press(tester, key, modifier: LogicalKeyboardKey.altLeft);
  Future<void> control(WidgetTester tester, LogicalKeyboardKey key) =>
      _press(tester, key, modifier: LogicalKeyboardKey.controlLeft);

  final header = find.byKey(const Key('calendar-header'));
  final periodTitle = find.byKey(const Key('calendar-period'));
  final legend = find.byKey(const Key('calendar-legend'));
  final todayCell = find.byKey(const Key('month-today-cell'));
  final dayHeader = find.byKey(const Key('week-day-header'));
  final canEdit = CalendarEditing(
    create: (_) async {},
    update: (_, _, _, _) async {},
    saveDefaults: (_, _) async {},
  );

  for (final points in [12.0, 18.0]) {
    for (final (width, height) in [
      (640.0, 480.0),
      (1000.0, 720.0),
      (1440.0, 900.0),
      (2000.0, 1080.0),
    ]) {
      final tag = '${width.toInt()}-${points.toInt()}pt';
      testWidgets('calendar header in all views at $tag', (tester) async {
        final desktopHeader = width != 1000;
        if (desktopHeader) _WindowChannel();
        await _size(tester, Size(width, height));
        final prefs = ValueNotifier(
          const CalendarPreferences({'weekNumbers': 'true'}),
        );
        addTearDown(prefs.dispose);
        await _paint(
          tester,
          screen(
            sample: _monthFeedback(),
            editing: canEdit,
            now: DateTime.utc(2026, 11, 30, 13, 30),
          ),
          locale: const Locale('en'),
          desktop: DesktopAppearance(
            points: points,
            timeLocale: feedbackDesktop.timeLocale,
            firstWeekday: feedbackDesktop.firstWeekday,
          ),
          preferences: prefs,
          window: desktopHeader ? DesktopWindow() : null,
        );

        for (final (view, icon, label, type, nextLabel) in [
          (
            CalendarView.month,
            Icons.calendar_month_outlined,
            'Month',
            MonthView,
            'Week',
          ),
          (
            CalendarView.week,
            Icons.view_week_outlined,
            'Week',
            WeekView,
            'Agenda',
          ),
          (
            CalendarView.agenda,
            Icons.view_agenda_outlined,
            'Agenda',
            AgendaView,
            null,
          ),
        ]) {
          expect(find.byType(type), findsOneWidget);
          final compactControl = find.widgetWithIcon(IconButton, icon);
          final viewControl = compactControl.evaluate().isNotEmpty
              ? compactControl
              : find.descendant(of: header, matching: find.text(label));
          if (width == 640 && points == 18) {
            expect(compactControl, findsOneWidget);
          }
          final headerBounds = tester.getRect(header);
          final today = find.descendant(
            of: header,
            matching: find.text('Today'),
          );
          final controlY = tester.getCenter(today).dy;
          Rect controlBounds(Finder finder) {
            final match = find.descendant(of: header, matching: finder);
            expect(match.hitTestable(), findsOneWidget);
            final bounds = tester.getRect(match);
            expect(bounds.center.dy, closeTo(controlY, 0.5));
            expect(headerBounds.contains(bounds.center), isTrue);
            return bounds;
          }

          final previous = controlBounds(find.byIcon(Icons.chevron_left));
          final next = controlBounds(find.byIcon(Icons.chevron_right));
          final switcher = controlBounds(viewControl);
          final sync = controlBounds(find.byIcon(Icons.cloud_done_outlined));
          final search = controlBounds(find.byIcon(Icons.search));
          final menu = controlBounds(find.byIcon(Icons.menu));
          controlBounds(find.byIcon(Icons.view_sidebar_outlined));
          controlBounds(find.byIcon(Icons.add));
          expect(previous.right, lessThan(next.left));
          expect(next.right, lessThan(switcher.left));
          expect(switcher.right, lessThan(sync.left));
          expect(sync.right, lessThan(search.left));
          expect(search.right, lessThan(menu.left));
          if (desktopHeader) {
            final minimize = controlBounds(find.byIcon(Icons.remove));
            final maximize = controlBounds(find.byIcon(Icons.crop_square));
            final close = controlBounds(find.byIcon(Icons.close));
            expect(menu.right, lessThan(minimize.left));
            expect(minimize.right, lessThan(maximize.left));
            expect(maximize.right, lessThan(close.left));
            expect(
              tester.getRect(find.byTooltip('Close window (Ctrl+Q)')).right,
              closeTo(headerBounds.right - 12, 0.1),
            );
            for (final label in [
              'Minimize window',
              'Maximize window',
              'Close window (Ctrl+Q)',
            ]) {
              expect(tester.getSemantics(find.byTooltip(label)).tooltip, label);
            }
            await _shot(tester, 'phase7-${view.name}-$tag');
          } else {
            expect(find.byType(DragToMoveArea), findsNothing);
            expect(find.byTooltip('Close window (Ctrl+Q)'), findsNothing);
          }
          final title = tester.getRect(periodTitle);
          final titleWidget = tester.widget<Text>(periodTitle);
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: periodTitle, matching: find.byType(RichText)),
          );
          final lines = paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: titleWidget.data!.length,
            ),
          );
          expect(lines.map((line) => line.top).toSet(), hasLength(1));
          expect(headerBounds.contains(title.center), isTrue);
          final titleInRow = title.center.dy < controlY + 0.5;
          if (width >= 1440 || width == 1000 && points == 12) {
            expect(titleInRow, isTrue);
          } else if (width == 640) {
            expect(titleInRow, isFalse);
          }
          if (!titleInRow) {
            expect(title.top, greaterThan(tester.getRect(today).bottom));
          }
          final expectedPeriod = view == CalendarView.week
              ? 'Week 49 · 30. 11. – 6. 12.'
              : 'Listopad';
          expect(titleWidget.data, startsWith(expectedPeriod));
          expect(titleWidget.semanticsLabel, '$expectedPeriod 2026');
          await _shot(tester, 'header-${view.name}-$tag', crop: header);

          if (view == CalendarView.week && width == 1000) {
            final currentDay = find.descendant(
              of: dayHeader,
              matching: find.text('Po 30'),
            );
            final dayBounds = tester.getRect(dayHeader);
            expect(
              dayBounds.height,
              closeTo(tester.getSize(currentDay).height + 8, 0.01),
            );
            final invertedCell = tester.widget<Container>(
              find
                  .ancestor(of: currentDay, matching: find.byType(Container))
                  .first,
            );
            expect(invertedCell.color, ink);
            expect(tester.widget<Text>(currentDay).style?.color, Colors.white);
            await _shot(
              tester,
              'week-day-header-${points.toInt()}pt',
              crop: dayHeader,
            );
          }

          if (nextLabel != null) {
            if (compactControl.evaluate().isNotEmpty) {
              await tester.tap(compactControl);
              await tester.pumpAndSettle();
            }
            await tester.tap(find.text(nextLabel).hitTestable());
            await tester.pumpAndSettle();
          }
        }
      });
    }

    testWidgets('phase 6b month today and overflow at ${points.toInt()}pt', (
      tester,
    ) async {
      await _size(tester, const Size(1000, 620));
      final prefs = ValueNotifier(
        const CalendarPreferences({'monthZoom': '1'}),
      );
      addTearDown(prefs.dispose);
      await _paint(
        tester,
        screen(
          sample: _phase6bSample(crowdedToday: true),
          now: DateTime.utc(2026, 11, 30, 13, 30),
        ),
        locale: const Locale('en'),
        desktop: DesktopAppearance(
          points: points,
          timeLocale: feedbackDesktop.timeLocale,
          firstWeekday: feedbackDesktop.firstWeekday,
        ),
        preferences: prefs,
      );
      final decoration =
          tester.widget<DecoratedBox>(todayCell).decoration as BoxDecoration;
      expect(decoration.border, Border.all(color: ink, width: 3));
      final bounds = tester.getRect(todayCell);
      expect(
        bounds.height,
        closeTo(tester.getSize(row(lastWeek)).height, 0.01),
      );
      final event = chip('Tankování');
      final overflow = find.descendant(
        of: row(lastWeek),
        matching: find.text('+2'),
      );
      for (final content in [event, overflow]) {
        expect(content.hitTestable(), findsOneWidget);
        final contentBounds = tester.getRect(content);
        expect(bounds.deflate(3).contains(contentBounds.topLeft), isTrue);
        expect(contentBounds.bottom, lessThanOrEqualTo(bounds.bottom - 3));
      }
      await _shot(tester, 'month-today-${points.toInt()}pt');
      await tester.tap(overflow);
      await tester.pumpAndSettle();
      expect(find.text('Porada').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Close (Esc)'));
      await tester.pumpAndSettle();
      await tester.tap(event);
      await tester.pumpAndSettle();
      expect(find.text('Tankování').hitTestable(), findsWidgets);
    });
  }

  testWidgets('event tooltips name the time, all day or the date range', (
    tester,
  ) async {
    final calendar = CalendarInfo(
      href: _local.resolve('personal/'),
      name: 'Kalendář',
    );
    CalendarEvent event(DateTime start, DateTime end, {bool allDay = false}) =>
        CalendarEvent(
          calendar: calendar,
          start: start,
          end: end,
          allDay: allDay,
          title: 'Událost',
        );
    final cases = [
      (
        event(
          DateTime.utc(2026, 11, 27, 16, 30),
          DateTime.utc(2026, 11, 27, 17, 30),
        ),
        '16:30–17:30',
      ),
      (
        event(
          DateTime.utc(2026, 11, 30, 13, 45),
          DateTime.utc(2026, 11, 30, 13, 45),
        ),
        '13:45',
      ),
      (
        event(
          DateTime.utc(2026, 10, 28),
          DateTime.utc(2026, 10, 29),
          allDay: true,
        ),
        null,
      ),
      (
        event(
          DateTime.utc(2026, 11, 27),
          DateTime.utc(2026, 11, 30),
          allDay: true,
        ),
        '27. 11. – 29. 11.',
      ),
      (
        event(DateTime.utc(2026, 11, 27, 16), DateTime.utc(2026, 11, 29, 18)),
        '27. 11. 16:00 – 29. 11. 18:00',
      ),
      (
        event(
          DateTime.utc(2026, 12, 31),
          DateTime.utc(2027, 1, 3),
          allDay: true,
        ),
        '31. 12. 2026 – 2. 1. 2027',
      ),
    ];
    for (final (locale, allDay) in [
      (const Locale('cs'), 'Celý den'),
      (const Locale('en'), 'All day'),
    ]) {
      late Dates dates;
      await _paint(
        tester,
        Builder(
          builder: (context) {
            dates = Dates(context);
            return const SizedBox();
          },
        ),
        locale: locale,
        desktop: feedbackDesktop,
      );
      expect(
        [for (final (event, _) in cases) dates.eventTime(event)],
        [for (final (_, time) in cases) time ?? allDay],
      );
    }
  });

  testWidgets('phase 6b collapsed legend and marker and chip tooltips', (
    tester,
  ) async {
    await _size(tester, const Size(640, 560));
    Iterable<String> accessibleTooltips() => tester.semantics
        .simulatedAccessibilityTraversal()
        .map((node) => node.getSemanticsData().tooltip);
    await _paint(
      tester,
      screen(sample: _phase6bSample(), now: DateTime.utc(2026, 11, 30, 13, 30)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    Finder legendName(String name) =>
        find.descendant(of: legend, matching: find.text(name));
    final personal = legendName('Kalendář');
    final work = legendName('Práce a pravidelné porady');
    final family = legendName('Rodina a společné události');
    expect(
      tester.getSemantics(personal).getSemanticsData().label,
      'K · Kalendář',
    );
    expect(work.hitTestable(), findsOneWidget);
    expect(family.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(family).dy,
      greaterThan(tester.getTopLeft(personal).dy),
    );
    expect(legendName('Hidden'), findsNothing);
    expect(legendName('Unavailable'), findsNothing);
    await _shot(tester, 'legend-month-640-18pt', crop: legend);

    final event = chip('Tankování');
    final marker = find.descendant(
      of: event,
      matching: find.byType(CalendarMarker),
    );
    expect(accessibleTooltips(), contains('Tankování · 13:45 · Kalendář'));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(header));
    await mouse.moveTo(tester.getCenter(marker));
    await tester.pump();
    expect(find.text('K · Kalendář'), findsNothing);
    await tester.pump(const Duration(milliseconds: 499));
    expect(find.text('K · Kalendář'), findsNothing);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('K · Kalendář'), findsOneWidget);
    expect(find.text('Tankování · 13:45 · Kalendář'), findsNothing);
    await _shot(tester, 'marker-tooltip');
    await mouse.moveTo(
      tester.getCenter(
        find.descendant(of: event, matching: find.text('Tankování')),
      ),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 600));
    expect(find.text('Tankování · 13:45 · Kalendář'), findsOneWidget);
    await _shot(tester, 'event-tooltip');
    await mouse.removePointer();
    await tester.pumpAndSettle();

    await selectView(tester, LogicalKeyboardKey.digit2);
    expect(legend, findsOneWidget);
    await _shot(tester, 'legend-week-640-18pt', crop: legend);
    await selectView(tester, LogicalKeyboardKey.digit3);
    expect(legend, findsNothing);
    tester.view.physicalSize = const Size(1440, 900);
    await selectView(tester, LogicalKeyboardKey.digit2);
    final sidebar = find.byKey(const Key('calendar-sidebar'));
    expect(sidebar, findsOneWidget);
    expect(legend, findsNothing);
    expect(accessibleTooltips(), contains('K · Kalendář'));
    await _press(tester, LogicalKeyboardKey.f9);
    await _press(tester, LogicalKeyboardKey.f9);
    expect(sidebar, findsNothing);
    expect(legend, findsOneWidget);
  });

  testWidgets('phase 6b week title preserves years across New Year', (
    tester,
  ) async {
    await _size(tester, const Size(1000, 640));
    await _paint(
      tester,
      screen(editing: canEdit, now: DateTime.utc(2026, 12, 31, 11)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    await selectView(tester, LogicalKeyboardKey.digit2);
    expect(tester.widget<Text>(periodTitle).data, '28. 12. 2026 – 3. 1. 2027');
    final todayButton = find.descendant(
      of: header,
      matching: find.text('Today'),
    );
    expect(
      tester.getTopLeft(periodTitle).dy,
      greaterThan(tester.getBottomLeft(todayButton).dy),
    );
  });

  testWidgets('startup, Today and date navigation reveal the month week row', (
    tester,
  ) async {
    await _size(tester, const Size(640, 480));
    await _paint(
      tester,
      screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 30, 13, 30)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    void visible(DateTime week) {
      final viewport = tester.getRect(grid(MonthView));
      final bounds = tester.getRect(row(week));
      expect(bounds.top, greaterThanOrEqualTo(viewport.top - 0.01));
      expect(bounds.bottom, lessThanOrEqualTo(viewport.bottom + 0.01));
    }

    visible(lastWeek);
    final point = tester.getCenter(grid(MonthView));
    await _wheel(tester, point, -2000);
    expect(position(tester, MonthView).pixels, 0);
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();
    visible(lastWeek);
    await _shot(tester, 'today-18pt-short');

    for (final (key, modifier) in [
      (LogicalKeyboardKey.keyT, LogicalKeyboardKey.controlLeft),
      (LogicalKeyboardKey.home, null),
      (LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.altLeft),
    ]) {
      await _wheel(tester, point, -2000);
      await _press(tester, key, modifier: modifier);
      visible(lastWeek);
    }

    for (var i = 0; i < 6; i++) {
      await control(tester, LogicalKeyboardKey.numpadAdd);
    }
    await control(tester, LogicalKeyboardKey.keyT);
    visible(lastWeek);
    await control(tester, LogicalKeyboardKey.digit0);

    tester.view.physicalSize = const Size(1440, 620);
    await tester.pumpAndSettle();
    final sidebar = find.byKey(const Key('calendar-sidebar'));
    await tester.tap(
      find.descendant(of: sidebar, matching: find.text('27')).first,
    );
    await tester.pumpAndSettle();
    visible(leadingWeek);
    await control(tester, LogicalKeyboardKey.keyF);
    await tester.enterText(find.byType(TextField), 'tankovani');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    visible(lastWeek);
  });

  testWidgets('Today reveals the current time in week and today in agenda', (
    tester,
  ) async {
    await _size(tester, const Size(640, 480));
    await _paint(
      tester,
      screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 30, 13, 30)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    await selectView(tester, LogicalKeyboardKey.digit2);
    final viewport = tester.getRect(grid(WeekView));
    double hourY(String hour) => tester.getTopLeft(hourTick(hour)).dy;
    void timeVisible() {
      final nowY = (hourY('14:00') + hourY('15:00')) / 2;
      expect(nowY, inInclusiveRange(viewport.top, viewport.bottom));
    }

    timeVisible();
    await _wheel(tester, viewport.center, -3000);
    expect(position(tester, WeekView).pixels, 0);
    await control(tester, LogicalKeyboardKey.keyT);
    timeVisible();

    await selectView(tester, LogicalKeyboardKey.digit3);
    final today = find.textContaining('Today ·');
    expect(today.hitTestable(), findsOneWidget);
    await _wheel(tester, tester.getCenter(grid(AgendaView)), 1500);
    expect(today.hitTestable(), findsNothing);
    await _press(tester, LogicalKeyboardKey.home);
    expect(today.hitTestable(), findsOneWidget);

    await selectView(tester, LogicalKeyboardKey.digit2);
    await control(tester, LogicalKeyboardKey.keyF);
    await tester.enterText(find.byType(TextField), 'Servis vozidla');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Servis vozidla').hitTestable().last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<EventDetails>(find.byType(EventDetails)).event.title,
      'Servis vozidla',
    );
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(EventDetails), findsNothing);
    expect(find.text('Pá 30'), findsOneWidget);
    expect(hourTick('11:00').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'one-off Friday service is visible above the weekly all-day event',
    (tester) async {
      await _size(tester, const Size(1440, 740));
      final prefs = ValueNotifier(
        const CalendarPreferences({'monthZoom': '1'}),
      );
      addTearDown(prefs.dispose);
      await _paint(
        tester,
        screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 1, 10)),
        locale: const Locale('en'),
        desktop: feedbackDesktop,
        preferences: prefs,
      );
      await tester.tap(find.byIcon(Icons.view_sidebar_outlined));
      await tester.pumpAndSettle();
      final first = row(leadingWeek);
      final service = find.descendant(
        of: first,
        matching: chip('Servis vozidla'),
      );
      final kombucha = find.descendant(of: first, matching: chip('Kombucha'));
      expect(service.hitTestable(), findsOneWidget);
      expect(kombucha.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(service).bottom,
        lessThanOrEqualTo(tester.getRect(kombucha).top),
      );
      expect(
        find.descendant(of: first, matching: find.text('+1')),
        findsNothing,
      );
      await _shot(tester, 'ranked-friday');
    },
  );

  testWidgets('two one-line events share a zoomed-out month cell at 18pt', (
    tester,
  ) async {
    // The author's window: the whole month at the smallest zoom, sidebar closed.
    await _size(tester, const Size(1568, 846));
    final prefs = ValueNotifier(const CalendarPreferences({'monthZoom': '1'}));
    addTearDown(prefs.dispose);
    await _paint(
      tester,
      screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 30, 13, 30)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
      preferences: prefs,
    );
    await tester.tap(find.byIcon(Icons.view_sidebar_outlined));
    await tester.pumpAndSettle();
    expect(legend, findsOneWidget);
    expect(position(tester, MonthView).maxScrollExtent, 0);
    expect(
      tester.getRect(row(lastWeek)).bottom,
      closeTo(tester.getRect(grid(MonthView)).bottom, 0.5),
    );
    final first = row(leadingWeek);
    for (final title in ['Servis vozidla', 'Kombucha']) {
      expect(
        find.descendant(of: first, matching: chip(title)).hitTestable(),
        findsOneWidget,
      );
    }
    expect(find.descendant(of: first, matching: find.text('+1')), findsNothing);
    await _shot(tester, 'month-two-lanes-18pt');
  });

  testWidgets(
    'ranks one-offs, series overrides and recurring bars in consistent lanes',
    (tester) async {
      await _size(tester);
      final events = EventIndex(
        _monthFeedback(many: true),
        prague,
      ).window(leadingWeek, DateTime.utc(2026, 11, 2)).events;
      Future<void> month(int zoom) => _paint(
        tester,
        Scaffold(
          body: MonthView(
            first: leadingWeek,
            selected: leadingWeek,
            today: leadingWeek,
            events: events,
            zoom: zoom,
            onSelect: (_) {},
            onEvent: (_, _) {},
          ),
        ),
      );
      double top(String title) => tester.getTopLeft(chip(title)).dy;
      await month(8);
      final fridayOrder = [
        'Servis vozidla',
        'Odpolední schůzka',
        'Volno',
        'Brzká porada',
        'Přesunutá porada',
        'Výuka',
        'Kombucha',
      ];
      final tops = fridayOrder.map(top).toList();
      expect(tops, orderedEquals([...tops]..sort()));
      expect(tops.toSet(), hasLength(fridayOrder.length));
      expect(top('Předání klíčů'), top('Servis vozidla'));
      expect(top('Sobotní běh'), top('Servis vozidla'));
      final bar = tester.getRect(chip('Výuka'));
      for (final title in ['Předání klíčů', 'Servis vozidla', 'Sobotní běh']) {
        final x = tester.getCenter(chip(title)).dx;
        expect(x, inInclusiveRange(bar.left, bar.right));
      }

      // Low enough that the smallest zoom has to shrink the rows below the window.
      tester.view.physicalSize = const Size(1440, 400);
      await month(1);
      expect(chip('Výuka'), findsNothing);
      final first = row(leadingWeek);
      expect(
        find.descendant(of: first, matching: find.text('+1')),
        findsNWidgets(2),
      );
      expect(
        find.descendant(of: first, matching: find.text('+6')),
        findsOneWidget,
      );
      tester.view.physicalSize = const Size(1440, 1020);
      final partial = <int>{};
      for (var zoom = 1; zoom < 8; zoom++) {
        await month(zoom);
        final week = row(leadingWeek);
        final servis = tester.getRect(chip('Servis vozidla'));
        final friday = servis.center.dx;
        final more = find.descendant(
          of: week,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Text && (widget.data?.startsWith('+') ?? false),
          ),
        );
        final fridayMore = [
          for (var i = 0; i < more.evaluate().length; i++)
            if ((tester.getRect(more.at(i)).left - servis.left).abs() < 12)
              more.at(i),
        ];
        if (fridayMore.isEmpty) continue;
        final chips = find.descendant(
          of: week,
          matching: find.byType(EventChip),
        );
        final shown = [
          for (var i = 0; i < chips.evaluate().length; i++)
            if (tester.getRect(chips.at(i)) case final rect
                when rect.left <= friday && rect.right >= friday)
              (rect.top, tester.widget<EventChip>(chips.at(i)).event.title),
        ]..sort((a, b) => a.$1.compareTo(b.$1));
        await tester.tap(fridayMore.single);
        await tester.pumpAndSettle();
        if (zoom == 1) await _shot(tester, 'ranked-friday-popover');
        final listed = [
          for (final row in tester.widgetList<EventRow>(find.byType(EventRow)))
            row.event.title,
        ];
        expect(listed.take(shown.length), [
          for (final (_, title) in shown) title,
        ]);
        expect(listed, fridayOrder);
        if (shown.length > 1) partial.add(shown.length);
        await tester.tap(find.byTooltip('Zavřít (Esc)'));
        await tester.pumpAndSettle();
      }
      expect(partial, isNotEmpty);

      await _paint(
        tester,
        Scaffold(
          body: WeekView(
            first: leadingWeek,
            selected: leadingWeek,
            now: leadingWeek,
            events: events,
            onEvent: (_, _) {},
          ),
        ),
      );
      expect(top('Volno'), lessThan(top('Výuka')));
      expect(top('Výuka'), lessThan(top('Kombucha')));
      expect(tester.takeException(), isNull);
    },
  );

  for (final points in [12.0, 18.0]) {
    for (final size in [
      const Size(640, 760),
      const Size(1440, 840),
      const Size(1920, 1080),
    ]) {
      final tag = '${size.width.toInt()}-${points.toInt()}pt';
      testWidgets('chip titles use whole words at $tag', (tester) async {
        await _size(tester, size);
        await _paint(
          tester,
          screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 1, 10)),
          locale: const Locale('en'),
          desktop: DesktopAppearance(
            family: _fontName,
            points: points,
            timeLocale: 'cs_CZ.UTF-8',
            firstWeekday: DateTime.monday,
          ),
        );
        const long = 'Doručování dokumentů';
        final longLine = monthTitleLines(long).first;
        final longText = tester.widget<Text>(longLine);
        expect(longText.maxLines, 1);
        expect(longText.overflow, TextOverflow.ellipsis);
        final longParagraph = tester.renderObject<RenderParagraph>(longLine);
        if (size.width == 640) {
          expect(longParagraph.didExceedMaxLines, isTrue);
          final short = monthTitleLines('Skulkyho narozeniny').hitTestable();
          expect(short, findsWidgets);
          for (final line in tester.renderObjectList<RenderParagraph>(short)) {
            expect(line.maxLines, 1);
            expect(line.didExceedMaxLines, isTrue);
          }
        }
        const words = 'Den boje za svobodu';
        if (size.width == 640) {
          final lines = monthTitle(tester, words);
          expect(lines.length, greaterThan(1));
          expect(words.startsWith(lines.join(' ').replaceAll('…', '')), isTrue);
          expect(
            words.split(' '),
            contains(lines.last.split(' ').last.replaceAll('…', '')),
          );
          final first = monthTitleLines(words).first;
          final paragraph = tester.renderObject<RenderParagraph>(first);
          expect(paragraph.didExceedMaxLines, isFalse);
          final marker = find.descendant(
            of: chip(words),
            matching: find.byType(CalendarMarker),
          );
          final firstLine = paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: 0, extentOffset: lines.first.length),
              )
              .single;
          final firstMid =
              tester.getTopLeft(first).dy +
              (firstLine.top + firstLine.bottom) / 2;
          expect(tester.getCenter(marker).dy, closeTo(firstMid, 4));
        }
        expect(tester.takeException(), isNull);
        await _shot(tester, 'chips-$tag');
      });
    }
  }

  final wrapCalendar = CalendarInfo(
    href: _local.resolve('personal/'),
    name: 'Kalendář',
  );
  CalendarEvent wrapEvent(String title, int day, {int? hour, int days = 1}) {
    final date = DateTime.utc(2026, 11, day, hour ?? 0);
    return CalendarEvent(
      calendar: wrapCalendar,
      start: date,
      end: hour == null
          ? DateTime.utc(2026, 11, day + days)
          : date.add(const Duration(hours: 1)),
      allDay: hour == null,
      title: title,
    );
  }

  final november = DateTime.utc(2026, 11, 2);
  Future<void> wrapMonth(
    WidgetTester tester,
    List<CalendarEvent> events, {
    required int zoom,
    required double points,
    DateTime? first,
  }) => _paint(
    tester,
    Scaffold(
      body: MonthView(
        first: first ?? november,
        selected: first ?? november,
        today: november,
        events: events,
        zoom: zoom,
        onSelect: (_) {},
        onEvent: (_, _) {},
      ),
    ),
    desktop: DesktopAppearance(
      family: _fontName,
      points: points,
      timeLocale: 'cs_CZ.UTF-8',
      firstWeekday: DateTime.monday,
    ),
  );

  for (final (width, points) in [
    (1440.0, 12.0),
    (1600.0, 18.0),
    (640.0, 18.0),
  ]) {
    final tag = '${width.toInt()}-${points.toInt()}pt';
    testWidgets('month titles use the extra zoom height at $tag', (
      tester,
    ) async {
      await _size(tester, Size(width, 840));
      final (early, late) = width == 640
          ? ('Den boje za mír a za lepší svět', 'Jít do lesa a pak zase zpět')
          : (
              'Den boje za svobodu a demokracii s večerním setkáním na náměstí',
              'Elinka do Taškentu na návštěvu a potom večer zpátky domů za rodinou',
            );
      final events = [
        for (var day = -5; day < 37; day++)
          wrapEvent(
            '${day < 9 ? early : late} ${day + 6}',
            day,
            hour: day.isEven ? 11 : null,
          ),
      ];
      const zoomedIn = 8;
      const zoomedOut = 1;
      await wrapMonth(
        tester,
        events,
        zoom: zoomedIn,
        points: points,
        first: leadingWeek,
      );
      expect(find.byType(EventChip), findsNWidgets(events.length));
      for (final event in events) {
        final lines = monthTitle(tester, event.title);
        expect(lines.length, greaterThan(1));
        expect(lines.join(' '), event.title);
        for (final line in tester.renderObjectList<RenderParagraph>(
          monthTitleLines(event.title),
        )) {
          expect(line.didExceedMaxLines, isFalse, reason: event.title);
        }
      }
      final timed = find.descendant(
        of: chip(events[1].title),
        matching: find.text('11:00'),
      );
      expect(timed, width == 640 ? findsNothing : findsOneWidget);
      expect(find.text('+1'), findsNothing);
      expect(tester.takeException(), isNull);
      await _shot(tester, 'month-titles-in-$tag');

      // The smallest zoom fills the window, so only a low window makes it truncate.
      tester.view.physicalSize = Size(width, 520);
      await wrapMonth(
        tester,
        events,
        zoom: zoomedOut,
        points: points,
        first: leadingWeek,
      );
      expect(find.byType(EventChip), findsNWidgets(events.length));
      expect(find.text('+1'), findsNothing);
      for (final event in events) {
        expect(monthTitle(tester, event.title).join(' '), isNot(event.title));
      }
      expect(tester.takeException(), isNull);
      await _shot(tester, 'month-titles-out-$tag');
    });
  }

  testWidgets('month gives three ranked events one line before wrapping', (
    tester,
  ) async {
    await _size(tester, const Size(1440, 460));
    const first = 'Kontrola vozidla a výměna předních brzd v servisu';
    const second = 'Odpolední schůzka v knihovně a setkání s organizátory';
    const third = 'Celodenní návštěva přátel z Olomouce a okolí';
    final events = [
      wrapEvent(third, 3),
      wrapEvent(second, 3, hour: 13),
      wrapEvent(first, 3, hour: 9),
    ];
    await wrapMonth(tester, events, zoom: 3, points: 12);
    expect(monthTitle(tester, first), hasLength(2));
    expect(monthTitle(tester, second), hasLength(1));
    expect(monthTitle(tester, third), hasLength(1));
    expect(find.text('+1'), findsNothing);
    expect(
      tester.getBottomLeft(chip(first)).dy,
      lessThan(tester.getTopLeft(chip(second)).dy),
    );
    expect(
      tester.getBottomLeft(chip(second)).dy,
      lessThan(tester.getTopLeft(chip(third)).dy),
    );
    await _shot(tester, 'month-ranked-three');

    await wrapMonth(tester, events, zoom: 1, points: 12);
    expect(chip(first), findsOneWidget);
    expect(chip(second), findsNothing);
    expect(chip(third), findsNothing);
    expect(find.text('+2'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _shot(tester, 'month-ranked-overflow');
  });

  testWidgets('month keeps a spanning bar aligned beside wrapped titles', (
    tester,
  ) async {
    await _size(tester, const Size(640, 760));
    const before = 'Jít s lidmi do kina dnes';
    const after = 'Den boje za mír';
    const bar = 'Návštěva delegace a několik dnů společného programu v Plzni';
    const overlong = 'Nejnezobhospodařovávatelnější pole';
    await wrapMonth(
      tester,
      [
        wrapEvent(before, 3, hour: 9),
        wrapEvent('Čaj', 4, hour: 12),
        wrapEvent(bar, 3, days: 2),
        wrapEvent(after, 4),
        wrapEvent(overlong, 5),
      ],
      zoom: 8,
      points: 18,
    );
    expect(monthTitle(tester, before).join(' '), before);
    expect(monthTitle(tester, after).join(' '), after);
    for (final title in [before, after]) {
      for (final line in tester.renderObjectList<RenderParagraph>(
        monthTitleLines(title),
      )) {
        expect(line.didExceedMaxLines, isFalse, reason: title);
      }
    }
    final barTitle = find.descendant(of: chip(bar), matching: find.text(bar));
    final barParagraph = tester.renderObject<RenderParagraph>(barTitle);
    expect(barParagraph.maxLines, 1);
    expect(barParagraph.didExceedMaxLines, isTrue);
    final barRect = tester.getRect(chip(bar));
    final beforeRect = tester.getRect(chip(before));
    final afterRect = tester.getRect(chip(after));
    expect(barRect.left, beforeRect.left);
    expect(barRect.right, closeTo(afterRect.right, 0.01));
    expect(beforeRect.bottom, lessThan(barRect.top));
    expect(afterRect.top, greaterThan(barRect.bottom));
    final longLines = monthTitleLines(overlong);
    expect(longLines, findsNWidgets(2));
    expect(
      tester.renderObject<RenderParagraph>(longLines.first).didExceedMaxLines,
      isTrue,
    );
    expect(
      tester.widget<Text>(longLines.first).overflow,
      TextOverflow.ellipsis,
    );
    expect(tester.widget<Text>(longLines.last).data, 'pole');
    expect(tester.takeException(), isNull);
    await _shot(tester, 'month-bar-and-wrapped-titles-640-18pt');
  });

  group('zoom keys with the events GTK sends', () {
    Future<List<Map<String, String>>> open(
      WidgetTester tester, [
      CalendarPreferences initial = const CalendarPreferences(),
    ]) async {
      final prefs = ValueNotifier(initial);
      addTearDown(prefs.dispose);
      final saved = <Map<String, String>>[];
      await _size(tester);
      await _paint(
        tester,
        screen(),
        preferences: prefs,
        savePreferences: _storeIn(prefs, saved),
      );
      return saved;
    }

    int? monthZoom(WidgetTester tester) =>
        tester.widget<MonthView>(find.byType(MonthView)).zoom;

    testWidgets(
      'Ctrl zooms the month on the English layout, keypad and Czech layout',
      (tester) async {
        final saved = await open(tester);
        final keyboard = GtkKeyboard(tester);
        const steps = [
          (GtkKey.enEqual, false, 3),
          (GtkKey.enPlus, true, 4),
          (GtkKey.enMinus, false, 3),
          (GtkKey.zero, false, 2),
          (GtkKey.keypadAdd, false, 3),
          (GtkKey.keypadAdd, false, 4),
          (GtkKey.keypadSubtract, false, 3),
          (GtkKey.keypad0, false, 2),
          (GtkKey.czPlus, false, 3),
          (GtkKey.czPlus, false, 4),
          (GtkKey.czMinus, false, 3),
          (GtkKey.czEacute, false, 2),
          (GtkKey.czMinus, false, 1),
          (GtkKey.zero, true, 2),
        ];
        for (final (key, shift, level) in steps) {
          await keyboard.chord(key, shift: shift);
          expect(monthZoom(tester), level, reason: key.name);
        }
        expect(saved, [
          for (final (_, _, level) in steps) {'monthZoom': '$level'},
        ]);
      },
      variant: linux,
    );

    testWidgets(
      'zoom ignores the agenda and unrelated keys, then Ctrl+Shift+é resets it',
      (tester) async {
        final saved = await open(
          tester,
          const CalendarPreferences({'view': 'agenda', 'monthZoom': '3'}),
        );
        final keyboard = GtkKeyboard(tester);
        expect(find.byType(AgendaView), findsOneWidget);
        await keyboard.chord(GtkKey.czPlus);
        await keyboard.chord(GtkKey.czMinus);
        await keyboard.chord(GtkKey.zero, shift: true);
        expect(find.byType(AgendaView), findsOneWidget);
        expect(saved, isEmpty);

        await selectView(tester, LogicalKeyboardKey.digit1);
        expect(monthZoom(tester), 3);
        await keyboard.chord(GtkKey.czOne, shift: true);
        await keyboard.chord(GtkKey.enUnderscore, shift: true);
        await keyboard.chord(GtkKey.enParenRight, shift: true);
        await keyboard.chord(GtkKey.enEqual, control: false);
        await keyboard.chord(GtkKey.czPlus, control: false);
        await keyboard.chord(GtkKey.enMinus, control: false);
        await keyboard.chord(GtkKey.zero, control: false);
        expect(monthZoom(tester), 3);

        await keyboard.chord(GtkKey.zero, shift: true);
        expect(monthZoom(tester), 2);
        expect(saved, [
          {'view': 'month'},
          {'monthZoom': '2'},
        ]);
      },
      variant: linux,
    );
  });

  testWidgets(
    'wheel and keyboard zoom preserve the week time and save each grid level',
    (tester) async {
      await _size(tester, const Size(1440, 800));
      final prefs = ValueNotifier(const CalendarPreferences());
      addTearDown(prefs.dispose);
      final sample = _monthFeedback(many: true);
      Future<void> open() => _paint(
        tester,
        screen(sample: sample, now: DateTime.utc(2026, 11, 1, 10)),
        locale: const Locale('en'),
        desktop: feedbackDesktop,
        preferences: prefs,
        savePreferences: _storeIn(prefs),
      );
      await open();
      double rowHeight() => tester.getSize(row(leadingWeek)).height;
      final initial = rowHeight();
      final monthPointer = tester.getCenter(grid(MonthView));
      await _wheel(tester, monthPointer, 120, zoom: true);
      expect(rowHeight(), lessThan(initial));
      expect(prefs.value.zoom(GridZoom.month), 1);
      expect(chip('Volno'), findsNothing);
      await _shot(tester, 'month-zoom-out');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await _press(
        tester,
        LogicalKeyboardKey.equal,
        modifier: LogicalKeyboardKey.shiftLeft,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(rowHeight(), initial);
      await control(tester, LogicalKeyboardKey.numpadAdd);
      await _wheel(tester, monthPointer, -120, zoom: true);
      final enlarged = rowHeight();
      expect(enlarged, greaterThan(initial));
      final largerOffset = position(tester, MonthView).pixels;
      await _wheel(tester, monthPointer, 120);
      expect(position(tester, MonthView).pixels, greaterThan(largerOffset));
      expect(rowHeight(), enlarged);
      expect(chip('Volno'), findsOneWidget);
      await _wheel(tester, monthPointer, -3000);
      await _shot(tester, 'month-zoom-in');

      await selectView(tester, LogicalKeyboardKey.digit2);
      final weekRect = tester.getRect(grid(WeekView));
      final weekPointer = weekRect.topLeft + const Offset(240, 140);
      double hourHeight() =>
          tester.getTopLeft(find.text('11:00')).dy -
          tester.getTopLeft(find.text('10:00')).dy;
      double hourUnderPointer() =>
          (position(tester, WeekView).pixels + weekPointer.dy - weekRect.top) /
          hourHeight();
      final baseHourHeight = hourHeight();
      final anchor = hourUnderPointer();
      await _wheel(tester, weekPointer, -120, zoom: true);
      expect(hourHeight(), greaterThan(baseHourHeight));
      expect(hourUnderPointer(), closeTo(anchor, 0.001));
      expect(prefs.value.zoom(GridZoom.week), 1);
      expect(prefs.value.zoom(GridZoom.month), 4);
      await _shot(tester, 'week-zoomed');
      await control(tester, LogicalKeyboardKey.minus);
      expect(hourHeight(), closeTo(baseHourHeight, 0.001));
      await control(tester, LogicalKeyboardKey.numpadAdd);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await open();
      await selectView(tester, LogicalKeyboardKey.digit1);
      expect(rowHeight(), enlarged);
      await control(tester, LogicalKeyboardKey.digit0);
      expect(rowHeight(), initial);
      await selectView(tester, LogicalKeyboardKey.digit2);
      expect(hourHeight(), closeTo(baseHourHeight * 1.2, 0.001));
      await control(tester, LogicalKeyboardKey.digit0);
      expect(hourHeight(), closeTo(baseHourHeight, 0.001));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await _press(
        tester,
        LogicalKeyboardKey.slash,
        modifier: LogicalKeyboardKey.shiftLeft,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(find.text('Ctrl+Scroll / Ctrl++ / Ctrl+−'), findsOneWidget);
      expect(find.text('Ctrl+0'), findsOneWidget);
    },
  );

  testWidgets(
    'scales icons, toggles and clickable bounds with the desktop font',
    (tester) async {
      await _size(tester);
      Future<(double, double, double, double)> measure(double points) async {
        await _paint(
          tester,
          Scaffold(
            body: Column(
              children: [
                IconButton(onPressed: () {}, icon: const Icon(Icons.settings)),
                CalendarToggleTile(
                  title: const Text('Show calendar'),
                  value: true,
                  checkbox: true,
                  onChanged: (_) {},
                ),
                CalendarToggleTile(
                  title: const Text('Week numbers'),
                  value: true,
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
          desktop: DesktopAppearance(points: points),
        );
        return (
          tester.getRect(find.byIcon(Icons.settings)).width,
          tester.getRect(find.byType(IconButton)).height,
          tester.getRect(find.byType(Checkbox)).width,
          tester.getRect(find.byType(Switch)).width,
        );
      }

      final baseline = await measure(12);
      final large = await measure(18);
      expect(large.$1, greaterThan(baseline.$1 * 1.4));
      expect(large.$2, greaterThan(baseline.$2 * 1.4));
      expect(large.$3, greaterThan(baseline.$3 * 1.4));
      expect(large.$4, greaterThan(baseline.$4 * 1.4));
      final contrast =
          (Colors.white.computeLuminance() + 0.05) /
          (secondaryInk.computeLuminance() + 0.05);
      expect(contrast, greaterThanOrEqualTo(7));
    },
  );

  testWidgets(
    'calendar markers, sidebar selection and keyboard focus remain visible on e-ink',
    (tester) async {
      await _size(tester);
      await _paint(tester, screen());
      final markers = tester.widgetList<CalendarMarker>(
        find.byType(CalendarMarker),
      );
      expect(
        markers.map((marker) => marker.calendar.markerText).toSet(),
        containsAll(['O', 'P', 'R']),
      );
      expect(find.text('P'), findsWidgets);
      final sidebar = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.view_sidebar_outlined),
      );
      expect(sidebar.style?.side?.resolve({})?.width, 2);
      await _press(tester, LogicalKeyboardKey.tab);
      final focused = find.byWidgetPredicate(
        (widget) => widget is FocusOutline && widget.enabled,
      );
      expect(focused, findsWidgets);
      await _shot(tester, 'keyboard-focus');

      await _paint(
        tester,
        Scaffold(
          body: Center(
            child: FilledButton(
              autofocus: true,
              onPressed: () {},
              child: const Text('Save'),
            ),
          ),
        ),
      );
      expect(
        find.descendant(of: find.byType(FilledButton), matching: focused),
        findsOneWidget,
      );

      await _paint(
        tester,
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 340,
              child: selectField('Calendar', 0, ['Personal', 'Work'], (_) {}),
            ),
          ),
        ),
      );
      expect(
        tester.widget<InputDecorator>(find.byType(InputDecorator)).isFocused,
        isFalse,
      );
      await _press(tester, LogicalKeyboardKey.tab);
      expect(
        tester.widget<InputDecorator>(find.byType(InputDecorator)).isFocused,
        isTrue,
      );
    },
  );

  testWidgets(
    'a failed server reply offers client delivery with the scheduling code',
    (tester) async {
      await _size(tester);
      await _paint(
        tester,
        Scaffold(
          body: ReplyDialog(
            recipient: 'organizer@example.invalid',
            initial: ReplyDelivery.file,
            serverFailure: '3.8',
            run: (_) async => false,
          ),
        ),
        locale: const Locale('en'),
      );
      expect(
        find.textContaining('could not deliver the reply (3.8)'),
        findsOneWidget,
      );
      expect(find.text('Reply delivery'), findsOneWidget);
      await _shot(tester, 'reply-server-failure');
    },
  );

  testWidgets('meeting import asks before keeping participants', (
    tester,
  ) async {
    await _size(tester);
    final calendar = _sample().calendars.first;
    bool? drop;
    await _paint(
      tester,
      Scaffold(
        body: CalendarFileDialog<int>(
          title: 'Import calendar file',
          action: 'Import',
          calendars: [calendar],
          filename: 'meetings.ics',
          run: (_) async => fail('Meeting import requires an explicit choice'),
          withParticipants: (_, remove) async {
            drop = remove;
            return null;
          },
        ),
      ),
      locale: const Locale('en'),
    );
    expect(
      find.textContaining('contains meeting participants'),
      findsOneWidget,
    );
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    expect(drop, isNull);
    await _shot(tester, 'import-participants');
    await tester.tap(find.text('Remove participants from imported events'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await tester.pumpAndSettle();
    expect(drop, isFalse);
  });

  testWidgets('SMTP settings prompt for a new password after a server change', (
    tester,
  ) async {
    await _size(tester);
    final preferences = ValueNotifier(
      const CalendarPreferences({
        'replyDelivery': 'smtp',
        'smtpHost': 'previous.example.invalid',
        'smtpSender': 'sender@example.invalid',
        'smtpUser': 'fixture',
      }),
    );
    addTearDown(preferences.dispose);
    await _paint(
      tester,
      Scaffold(
        body: Center(
          child: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: InvitationSettings(
                actions: InvitationActions(
                  addresses: identities,
                  find: (_) async => null,
                  respond: (_, _, _, _, _) async => const InvitationWrite(null),
                  deliver: (_, _, _, _, _) async => false,
                  mailPreferences: (values, password) async {
                    expect(values['smtpHost'], 'other.example.invalid');
                    expect(password, isNull);
                    throw const SmtpPasswordRequired();
                  },
                ),
              ),
            ),
          ),
        ),
      ),
      locale: const Locale('en'),
      preferences: preferences,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'SMTP host'),
      'other.example.invalid',
    );
    await tester.tap(find.text('Save invitation settings'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter the SMTP password for this server, port and username.'),
      findsOneWidget,
    );
    await _shot(tester, 'smtp-password-binding');
  });

  testWidgets(
    'calendar management shows missing calendars and edits a monochrome marker',
    (tester) async {
      await _size(tester);
      final shared = CalendarInfo(
        href: _local.resolve('shared/'),
        name: 'Shared',
        available: false,
        marker: 'S',
      );
      String? marker;
      await _paint(
        tester,
        Scaffold(
          body: CalendarManagement(
            calendars: [shared],
            create: (_) async => fail('No calendar should be created'),
            setVisible: (_, _) async =>
                fail('Unavailable calendars cannot be turned on'),
            setMarker: (href, label) async {
              expect(href, shared.href);
              marker = label;
              return CalendarInfo(
                href: href,
                name: shared.name,
                available: false,
                marker: label,
              );
            },
          ),
        ),
        locale: const Locale('en'),
      );
      expect(find.text('Shared · Unavailable'), findsOneWidget);
      expect(
        tester
            .widget<CalendarToggleTile>(find.byType(CalendarToggleTile))
            .onChanged,
        isNull,
      );
      await tester.tap(find.byTooltip('Edit calendar'));
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextField, 'Calendar marker');
      await tester.enterText(field, 'Q');
      await _shot(tester, 'calendar-marker-edit');
      await tester.tap(
        find.widgetWithText(FilledButton, 'Done').hitTestable().last,
      );
      await tester.pumpAndSettle();
      expect(marker, 'Q');
      expect(find.text('Q'), findsOneWidget);
    },
  );

  testWidgets(
    'dense month and week grids render bounded lanes and page event details',
    (tester) async {
      await _size(tester);
      final day = DateTime.utc(2026, 9, 14);
      final start = day.add(const Duration(hours: 9));
      final calendar = _sample().calendars.first;
      final events = List.generate(
        1500,
        (n) => CalendarEvent(
          calendar: calendar,
          start: start,
          end: start.add(const Duration(hours: 1)),
          allDay: false,
          title: 'Meeting $n',
        ),
      );
      await _paint(
        tester,
        Scaffold(
          body: MonthView(
            first: day,
            selected: day,
            today: day,
            events: events,
            onSelect: (_) {},
            onEvent: (_, _) {},
          ),
        ),
      );
      expect(
        tester.widgetList<EventChip>(find.byType(EventChip)).length,
        lessThan(9),
      );
      await tester.tap(
        find.textContaining(RegExp(r'^\+149\d$')).hitTestable().last,
      );
      await tester.pumpAndSettle();
      expect(find.text('1–30 / 1500'), findsOneWidget);
      expect(find.byType(EventRow), findsNWidgets(30));
      await tester.tap(find.byTooltip('Další stránka').hitTestable().last);
      await tester.pumpAndSettle();
      expect(find.text('31–60 / 1500'), findsOneWidget);
      await _shot(tester, 'dense-day-page');

      await _paint(
        tester,
        Scaffold(
          body: WeekView(
            first: day,
            selected: day,
            now: day,
            events: events,
            onEvent: (_, _) {},
          ),
        ),
      );
      expect(find.byType(EventChip), findsNWidgets(3));
      expect(find.text('+1497'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a running sync shows its own icon at full contrast', (
    tester,
  ) async {
    await _size(tester);
    var syncs = 0;
    await _paint(tester, screen(sync: () => syncs++, status: SyncStatus.busy));
    final busy = find.widgetWithIcon(IconButton, Icons.hourglass_top);
    expect(busy, findsOneWidget);
    expect(find.widgetWithIcon(IconButton, Icons.sync), findsNothing);
    final icon = tester.widget<Icon>(
      find.descendant(of: busy, matching: find.byIcon(Icons.hourglass_top)),
    );
    final color =
        icon.color ??
        IconTheme.of(tester.element(find.byIcon(Icons.hourglass_top))).color;
    expect(color, ink);
    await tester.tap(busy);
    await tester.pump();
    expect(syncs, 0);
  });

  testWidgets('the editor names UTC as the zone of UTC times', (tester) async {
    await _size(tester);
    final calendar = _sample().calendars.firstWhere((item) => item.writable);
    final event = EventIndex(
      CalendarSnapshot(
        [calendar],
        [
          CalendarResource(
            calendar: calendar.href,
            href: calendar.href.resolve('utc.ics'),
            etag: '"utc"',
            raw: vcalendar(
              vevent('utc', [
                'SUMMARY:Remote call',
                'DTSTART:20261201T150000Z',
                'DTEND:20261201T153000Z',
              ]),
            ),
          ),
        ],
      ),
      prague,
    ).between(DateTime.utc(2026, 12, 1), DateTime.utc(2026, 12, 2)).single;
    await _paint(
      tester,
      Scaffold(
        body: EventEditor(
          initial: EventDraft.forEvent(event, prague),
          calendars: [calendar],
          zone: prague,
          save: (_) async => false,
        ),
      ),
    );
    expect(find.text('15:00'), findsOneWidget);
    expect(find.text('UTC'), findsOneWidget);
  });

  testWidgets(
    'week hour columns keep short overnight events and fit short chips at 18 pt',
    (tester) async {
      await _size(tester, const Size(1440, 900));
      final monday = DateTime.utc(2026, 9, 14);
      final calendar = _sample().calendars.first;
      CalendarEvent timed(String title, Duration start, Duration length) =>
          CalendarEvent(
            calendar: calendar,
            start: monday.add(start),
            end: monday.add(start + length),
            allDay: false,
            title: title,
          );
      const minutes = Duration(minutes: 1);
      await _paint(
        tester,
        Scaffold(
          body: WeekView(
            first: monday,
            selected: monday,
            now: monday,
            zoom: GridZoom.week.min,
            events: [
              timed('Night shift', const Duration(hours: 22), minutes * 240),
              timed('Late call', minutes * 1430, minutes * 20),
              timed('Last minute', minutes * 1439, minutes),
              timed('Pills', const Duration(hours: 9), minutes * 5),
              timed('Call back', minutes * 565, minutes * 5),
              timed(
                'Conference',
                const Duration(hours: 9),
                const Duration(days: 2),
              ),
            ],
            onEvent: (_, _) {},
          ),
        ),
        desktop: const DesktopAppearance(points: 18, timeLocale: 'cs_CZ'),
      );
      List<EventChip> chips(String title) =>
          tester.widgetList<EventChip>(chip(title)).toList();
      expect(chips('Night shift').map((chip) => chip.vertical), [true, true]);
      expect(chips('Late call').map((chip) => chip.vertical), [true, true]);
      expect(chips('Conference').map((chip) => chip.vertical), [false]);
      expect(
        tester
            .getRect(chip('Pills'))
            .overlaps(tester.getRect(chip('Call back'))),
        isFalse,
      );

      final grid = find
          .ancestor(of: chip('Pills'), matching: find.byType(Scrollable))
          .first;
      await tester.drag(grid, const Offset(0, -10000));
      await tester.pumpAndSettle();
      final viewport = tester.getRect(grid);
      for (final title in ['Last minute', 'Late call']) {
        final evening = [
          for (final element in chip(title).evaluate())
            if (element.renderObject case final RenderBox box)
              box.localToGlobal(Offset.zero) & box.size,
        ].where((rect) => rect.top > viewport.center.dy);
        expect(evening, hasLength(1), reason: title);
        expect(evening.single.bottom, lessThanOrEqualTo(viewport.bottom));
      }
    },
  );

  testWidgets('every month event is drawn in its cell or counted in +N', (
    tester,
  ) async {
    final random = Random(7);
    final base = Uri.parse('http://127.0.0.1:1/c/');
    final calendars = [
      CalendarInfo(href: base.resolve('a/'), name: 'Osobní', marker: 'O'),
      CalendarInfo(href: base.resolve('b/'), name: 'Práce', marker: 'PR'),
    ];
    String two(int value) => value.toString().padLeft(2, '0');
    String date(DateTime t) => '${t.year}${two(t.month)}${two(t.day)}';
    String time(DateTime t) => '${date(t)}T${two(t.hour)}${two(t.minute)}00';
    const words = [
      'Porada',
      'Zubař',
      'Výlet',
      'na',
      'Vysočinu',
      'vozidla',
      'x',
    ];
    CalendarSnapshot month(int count) {
      final resources = <CalendarResource>[];
      for (var i = 0; i < count; i++) {
        final start = DateTime.utc(2026, 10, 24).add(
          Duration(days: random.nextInt(46), minutes: random.nextInt(48) * 30),
        );
        final title = [
          for (var w = random.nextInt(6); w >= 0; w--)
            words[random.nextInt(words.length)],
        ].join(' ');
        final kind = random.nextInt(10);
        final calendar = calendars[random.nextInt(2)];
        resources.add(
          CalendarResource(
            calendar: calendar.href,
            href: calendar.href.resolve('$i.ics'),
            etag: '"$i"',
            raw: vcalendar(
              vevent('u$i', [
                'SUMMARY:$title',
                ...switch (kind) {
                  < 3 => ['DTSTART;VALUE=DATE:${date(start)}'],
                  < 5 => [
                    'DTSTART;VALUE=DATE:${date(start)}',
                    'DTEND;VALUE=DATE:${date(start.add(Duration(days: 2 + random.nextInt(9))))}',
                  ],
                  < 8 => [
                    'DTSTART:${time(start)}',
                    'DURATION:PT${30 + random.nextInt(4) * 30}M',
                  ],
                  < 9 => [
                    'DTSTART:${time(start)}',
                    'DTEND:${time(start.add(Duration(hours: 20 + random.nextInt(60))))}',
                  ],
                  _ => [
                    'DTSTART:${time(start)}',
                    'DURATION:PT1H',
                    'RRULE:FREQ=DAILY;INTERVAL=${1 + random.nextInt(3)};COUNT=${3 + random.nextInt(10)}',
                  ],
                },
              ]),
            ),
          ),
        );
      }
      return CalendarSnapshot(calendars, resources);
    }

    final problems = <String>[];
    var cells = 0;
    for (final size in const [Size(640, 480), Size(1440, 1020)]) {
      for (final points in const [10.5, 18.0]) {
        for (final zoom in const [1, 8]) {
          await _size(tester, size);
          final snapshot = month(60);
          final index = EventIndex(snapshot, tz.UTC);
          await _paint(
            tester,
            KeyedSubtree(
              key: UniqueKey(),
              child: CalendarScreen(
                index: index,
                calendars: snapshot.calendars,
                sync: () {},
                toggleCalendar: (_, _) {},
                openAccount: () {},
                now: () => DateTime.utc(2026, 11, 15, 9, 20),
              ),
            ),
            desktop: DesktopAppearance(points: points),
            preferences: ValueNotifier(
              CalendarPreferences({'monthZoom': '$zoom', 'sidebar': 'false'}),
            ),
          );
          for (
            var wait = 0;
            wait < 20 && find.byType(EventChip).evaluate().isEmpty;
            wait++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)),
            );
            await tester.pumpAndSettle();
          }
          final tag = '${size.width.toInt()} px, $points pt, zoom $zoom';
          final first = DateTime.utc(2026, 10, 26);
          final events = index.window(first, shiftDays(first, 42)).events;
          final chips = [
            for (final element in find.byType(EventChip).evaluate())
              (
                (element.widget as EventChip).event,
                tester.getRect(find.byWidget(element.widget)),
              ),
          ];
          final more = [
            for (final element in find.byType(TextButton).evaluate())
              if ((element.widget as TextButton).child
                  case Text(data: final String text?)
                  when RegExp(r'^\+\d+$').hasMatch(text))
                (
                  int.parse(text.substring(1)),
                  tester.getRect(find.byWidget(element.widget)),
                ),
          ];
          for (var a = 0; a < chips.length; a++) {
            for (var b = a + 1; b < chips.length; b++) {
              final overlap = chips[a].$2.intersect(chips[b].$2);
              if (overlap.width > .5 && overlap.height > .5) {
                problems.add(
                  '$tag: "${chips[a].$1.title}" overlaps "${chips[b].$1.title}"',
                );
              }
            }
          }
          for (final cell
              in find
                  .byWidgetPredicate(
                    (widget) =>
                        widget.runtimeType.toString() == '_DayBackground',
                  )
                  .evaluate()) {
            cells++;
            final day = (cell.widget as dynamic).day as DateTime;
            final rect = tester.getRect(find.byWidget(cell.widget));
            var shown = 0;
            for (final (event, chip) in chips) {
              if (chip.left <= rect.center.dx &&
                  rect.center.dx <= chip.right &&
                  chip.center.dy > rect.top &&
                  chip.center.dy < rect.bottom) {
                shown++;
                if (!onDay(event, day)) {
                  problems.add('$tag: "${event.title}" on ${date(day)}');
                }
                if (chip.top < rect.top - .5 ||
                    chip.bottom > rect.bottom + .5) {
                  problems.add(
                    '$tag: "${event.title}" clipped on ${date(day)}',
                  );
                }
              }
            }
            final hidden = more
                .where((button) => rect.contains(button.$2.center))
                .fold(0, (sum, button) => sum + button.$1);
            final expected = events.where((event) => onDay(event, day)).length;
            if (shown + hidden != expected) {
              problems.add(
                '$tag: ${date(day)} shows $shown + $hidden of $expected',
              );
            }
          }
        }
      }
    }
    expect(cells, greaterThan(0));
    expect(problems, isEmpty);
  });

  testWidgets('events opened from a +N list reach the normal open handler', (
    tester,
  ) async {
    await _size(tester);
    final day = DateTime.utc(2026, 9, 14);
    final start = day.add(const Duration(hours: 9));
    final calendar = _sample().calendars.first;
    final opened = <String>[];
    await _paint(
      tester,
      Scaffold(
        body: WeekView(
          first: day,
          selected: day,
          now: day,
          events: [
            for (var n = 0; n < 4; n++)
              CalendarEvent(
                calendar: calendar,
                start: start,
                end: start.add(const Duration(hours: 1)),
                allDay: false,
                title: 'Meeting $n',
              ),
          ],
          onEvent: (_, event) => opened.add(event.title),
        ),
      ),
    );
    await tester.tap(find.text('+1').hitTestable().last);
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .byWidgetPredicate(
            (widget) => widget is EventRow && widget.event.title == 'Meeting 3',
          )
          .hitTestable()
          .last,
    );
    await tester.pumpAndSettle();
    expect(opened, ['Meeting 3']);
  });

  testWidgets('deletion of an accepted meeting offers an undoable decline', (
    tester,
  ) async {
    await _size(tester);
    final message = sample('google');
    final calendar = _sample().calendars.firstWhere((item) => item.writable);
    final stored = changeInvitation(
      message,
      null,
      InvitationAction.accept,
      message.invitees(identities).single,
      prague,
      [],
    )!;
    final cached = CalendarResource(
      calendar: calendar.href,
      href: calendar.href.resolve('accepted.ics'),
      etag: '"accepted"',
      raw: stored.serialize(),
    );
    var declines = 0;
    await _paint(
      tester,
      CalendarScreen(
        index: EventIndex(CalendarSnapshot([calendar], [cached]), prague),
        calendars: [calendar],
        toggleCalendar: (_, _) {},
        sync: () {},
        openAccount: () {},
        now: () => DateTime.utc(2026, 12, 8),
        editing: CalendarEditing(
          create: (_) async {},
          update: (_, _, _, _) async => fail('Use the decline path'),
          saveDefaults: (_, _) async {},
        ),
        invitations: InvitationActions(
          addresses: identities,
          find: (_) async => cached,
          mailPreferences: (_, _) async {},
          respond: (meeting, action, identity, _, existing) async {
            expect(action, InvitationAction.decline);
            expect(identity?.parameter('PARTSTAT'), 'ACCEPTED');
            expect(existing, cached);
            declines++;
            return const InvitationWrite('METHOD:REPLY');
          },
          deliver: (_, _, _, _, _) async => false,
        ),
      ),
      locale: const Locale('en'),
    );
    await tester.tap(chip('Project review').hitTestable().last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit event').hitTestable().last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete event').hitTestable().last);
    await tester.pumpAndSettle();
    expect(find.text('Delete without replying'), findsOneWidget);
    await _shot(tester, 'delete-accepted-meeting');
    await tester.tap(find.text('Send decline').hitTestable().last);
    await tester.pumpAndSettle();
    expect(declines, 0);
    expect(find.text('Undo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(declines, 1);
    expect(find.byType(ReplyDialog), findsOneWidget);
  });

  testWidgets(
    'deleting an accepted series from its first occurrence offers the decline',
    (tester) async {
      await _size(tester);
      final calendar = _sample().calendars.firstWhere((item) => item.writable);
      final cached = CalendarResource(
        calendar: calendar.href,
        href: calendar.href.resolve('accepted-series.ics'),
        etag: '"accepted"',
        raw: vcalendar(
          vevent('accepted-series', [
            'SUMMARY:Accepted series',
            'DTSTART:20261201T090000Z',
            'DTEND:20261201T100000Z',
            'RRULE:FREQ=DAILY;COUNT=3',
            'ORGANIZER:mailto:organizer@example.invalid',
            'ATTENDEE;PARTSTAT=ACCEPTED:mailto:${identities.first}',
          ]),
        ),
      );
      var declines = 0;
      await _paint(
        tester,
        CalendarScreen(
          index: EventIndex(CalendarSnapshot([calendar], [cached]), prague),
          calendars: [calendar],
          toggleCalendar: (_, _) {},
          sync: () {},
          openAccount: () {},
          now: () => DateTime.utc(2026, 12, 1),
          editing: CalendarEditing(
            create: (_) async {},
            update: (_, _, _, _) async => fail('Use the decline path'),
            saveDefaults: (_, _) async {},
          ),
          invitations: InvitationActions(
            addresses: identities,
            find: (_) async => cached,
            mailPreferences: (_, _) async {},
            respond: (meeting, action, identity, _, existing) async {
              expect(action, InvitationAction.decline);
              expect(meeting.event.property('RECURRENCE-ID'), isNull);
              declines++;
              return const InvitationWrite('METHOD:REPLY');
            },
            deliver: (_, _, _, _, _) async => false,
          ),
        ),
        locale: const Locale('en'),
      );
      await tester.tap(chip('Accepted series').hitTestable().first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit event').hitTestable().last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete event').hitTestable().last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('This and following').hitTestable().last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send decline').hitTestable().last);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(declines, 1);
    },
  );

  testWidgets('responds from the cached event popover', (tester) async {
    await _size(tester, const Size(1120, 1020));
    final message = sample('google');
    final calendar = _sample().calendars.firstWhere((item) => !item.readOnly);
    final cached = CalendarResource(
      calendar: calendar.href,
      href: calendar.href.resolve('pending.ics'),
      etag: '"pending"',
      raw: message.root.setting('METHOD', null).serialize(),
    );
    InvitationAction? selected;
    await _paint(
      tester,
      CalendarScreen(
        index: EventIndex(CalendarSnapshot([calendar], [cached]), prague),
        calendars: [calendar],
        toggleCalendar: (_, _) {},
        sync: () {},
        openAccount: () {},
        now: () => DateTime.utc(2026, 12, 8),
        invitations: InvitationActions(
          addresses: identities,
          find: (_) async =>
              throw StateError('Cached events need no lookup to open'),
          respond: (_, action, _, _, existing) async {
            expect(existing, cached);
            selected = action;
            return const InvitationWrite(null);
          },
          deliver: (_, _, _, _, _) async => false,
          mailPreferences: (_, _) async {},
        ),
      ),
      locale: const Locale('en'),
      desktop: const DesktopAppearance(points: 18, timeLocale: 'cs_CZ'),
    );
    await tester.tap(chip('Project review'));
    await tester.pumpAndSettle();
    expect(find.text('Attendees'), findsOneWidget);
    final maybe = find.widgetWithText(OutlinedButton, 'Maybe');
    await tester.ensureVisible(maybe);
    await tester.pumpAndSettle();
    await _shot(tester, 'invitation-popover-18pt');
    await tester.tap(maybe);
    await tester.pumpAndSettle();
    expect(selected, InvitationAction.tentative);
  });

  testWidgets('closing the reply dialog preserves an uncertain SMTP result', (
    tester,
  ) async {
    await _size(tester);
    ReplyOutcome? outcome;
    await _paint(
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
                  run: (_) async => throw const SmtpFailure(uncertain: true),
                ),
              );
            },
            child: const Text('Open reply'),
          ),
        ),
      ),
      locale: const Locale('en'),
    );
    await tester.tap(find.text('Open reply'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Send by SMTP'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Could not confirm SMTP delivery'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(TextButton, 'Close'));
    await tester.pumpAndSettle();
    expect(outcome, ReplyOutcome.uncertain);
  });

  for (final points in [12.0, 18.0]) {
    testWidgets('invitation dialog at ${points.round()} pt', (tester) async {
      await _size(tester, const Size(980, 780));
      final message = sample('outlook');
      InvitationAction? selected;
      await _paint(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: OutlinedButton(
                onPressed: () => editDialog<InvitationWrite>(
                  context,
                  InvitationDialog(
                    message: message,
                    calendars: _sample().calendars
                        .where((item) => !item.readOnly)
                        .toList(),
                    zone: prague,
                    actions: InvitationActions(
                      addresses: identities,
                      find: (_) async => null,
                      respond: (_, action, _, _, _) async {
                        selected = action;
                        return const InvitationWrite(null);
                      },
                      deliver: (_, _, _, _, _) async => false,
                      mailPreferences: (_, _) async {},
                    ),
                  ),
                ),
                child: const Text('Open invitation'),
              ),
            ),
          ),
        ),
        locale: const Locale('en'),
        desktop: DesktopAppearance(points: points, timeLocale: 'cs_CZ'),
      );
      await tester.tap(find.text('Open invitation'));
      await tester.pumpAndSettle();
      expect(find.text('Project review'), findsOneWidget);
      expect(find.textContaining('Event time'), findsOneWidget);
      expect(find.textContaining('Local time'), findsOneWidget);
      expect(find.textContaining('Attendees'), findsOneWidget);
      final action = find.widgetWithText(FilledButton, 'Accept');
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await _shot(tester, 'invitation-${points.round()}pt');
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(selected, InvitationAction.accept);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('renders the Czech month, sidebar, overflow and event details', (
    tester,
  ) async {
    await _size(tester);
    (Uri, bool)? visibility;
    await _paint(
      tester,
      screen(toggle: (href, visible) => visibility = (href, visible)),
    );
    expect(find.byType(MonthView), findsOneWidget);
    expect(find.text('Září 2026'), findsNWidgets(2));
    expect(find.text('Po'), findsOneWidget);
    expect(chip('Plánování sprintu'), findsOneWidget);
    expect(find.text('Kalendáře'), findsOneWidget);
    final more = find.textContaining(RegExp(r'^\+\d+$'));
    expect(more, findsWidgets);
    await _shot(tester, 'month');
    await _shot(
      tester,
      'sidebar',
      crop: find.byKey(const Key('calendar-sidebar')),
    );
    await tester.tap(more.first);
    await tester.pumpAndSettle();
    expect(find.byType(EventRow), findsWidgets);
    expect(find.text('Školení v Brně'), findsOneWidget);
    await _shot(tester, 'overflow');
    await tester.tap(find.byTooltip('Zavřít (Esc)'));
    await tester.pumpAndSettle();
    await tester.tap(chip('Konzultace k rozpočtu'));
    await tester.pumpAndSettle();
    expect(find.byType(EventDetails), findsOneWidget);
    expect(find.text('Zítra, 14:00–15:00'), findsOneWidget);
    expect(find.text('Zasedací místnost B'), findsOneWidget);
    await _shot(tester, 'event-popover');
    await tester.tap(find.byTooltip('Zavřít (Esc)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rodina'));
    expect(visibility, (_local.resolve('family/'), false));
  });

  testWidgets('renders week overlaps, working hours and the Czech agenda', (
    tester,
  ) async {
    await _size(tester);
    await _paint(tester, screen());
    await _press(
      tester,
      LogicalKeyboardKey.digit2,
      modifier: LogicalKeyboardKey.altLeft,
    );
    expect(find.byType(WeekView), findsOneWidget);
    expect(find.text('08:00').hitTestable(), findsOneWidget);
    final sprint = tester.getRect(find.text('Plánování sprintu'));
    final keys = tester.getRect(find.text('Předání klíčů'));
    expect(sprint.left, lessThan(keys.left));
    expect(sprint.bottom, lessThan(340));
    await _shot(tester, 'week');
    await _press(
      tester,
      LogicalKeyboardKey.pageDown,
      modifier: LogicalKeyboardKey.controlLeft,
    );
    expect(find.byType(AgendaView), findsOneWidget);
    expect(find.textContaining('Dnes ·'), findsOneWidget);
    expect(find.text('14:00–15:00'), findsOneWidget);
    await _shot(tester, 'agenda');
  });

  testWidgets(
    'searches cached content and jumps to a result using the keyboard',
    (tester) async {
      await _size(tester);
      var synchronizations = 0;
      await _paint(tester, screen(sync: () => synchronizations++));
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.f9);
      expect(find.text('Kalendáře'), findsNothing);
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.f5);
      await _press(
        tester,
        LogicalKeyboardKey.keyR,
        modifier: LogicalKeyboardKey.controlLeft,
      );
      expect(synchronizations, 2);
      await _press(
        tester,
        LogicalKeyboardKey.keyF,
        modifier: LogicalKeyboardKey.controlLeft,
      );
      await tester.enterText(find.byType(TextField), 'Petřín');
      await tester.pumpAndSettle();
      final result = find.descendant(
        of: find.byKey(const Key('calendar-search-panel')),
        matching: find.text('Prohlídka hvězdárny'),
      );
      expect(result, findsOneWidget);
      await _shot(tester, 'search');
      await tester.tap(result);
      await tester.pumpAndSettle();
      final details = tester.widget<EventDetails>(find.byType(EventDetails));
      expect(details.event.title, 'Prohlídka hvězdárny');
      expect(details.keyboard, isFalse);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(find.byType(EventDetails), findsNothing);
      expect(find.text('Říjen 2026'), findsNWidgets(2));
      await _press(tester, LogicalKeyboardKey.home);
      expect(find.text('Září 2026'), findsNWidgets(2));
      await _press(tester, LogicalKeyboardKey.f10);
      expect(find.text('Účet CalDAV'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.escape);
    },
  );

  testWidgets(
    'holding Minimize shows its own tooltip without minimizing the window',
    (tester) async {
      await _size(tester);
      final platform = _WindowChannel();
      await _paint(
        tester,
        screen(),
        locale: const Locale('en'),
        window: DesktopWindow(),
      );
      final minimize = find.widgetWithIcon(IconButton, Icons.remove);
      final data = tester.getSemantics(minimize).getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.tooltip, 'Minimize window');
      await _hold(tester, minimize);
      expect(platform.count('minimize'), 0);
      expect(find.text('Minimize window'), findsOneWidget);
    },
    variant: linux,
  );

  testWidgets('only empty header space moves and maximizes the window', (
    tester,
  ) async {
    await _size(tester, const Size(1440, 900));
    final platform = _WindowChannel();
    await _paint(tester, screen(), window: DesktopWindow());

    final dragAreas = find.byType(DragToMoveArea);
    expect(find.ancestor(of: periodTitle, matching: dragAreas), findsOneWidget);
    for (final control in [
      find.text('Dnes'),
      find.text('Měsíc'),
      find.descendant(of: header, matching: find.byIcon(Icons.chevron_right)),
      find.byTooltip('Zavřít okno (Ctrl+Q)'),
    ]) {
      expect(control.hitTestable(), findsOneWidget);
      expect(find.ancestor(of: control, matching: dragAreas), findsNothing);
    }

    Future<void> doubleTap(Offset at) async {
      await tester.tapAt(at);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(at);
      await tester.pumpAndSettle();
    }

    final today = tester.getCenter(find.text('Dnes'));
    final period = tester.getCenter(periodTitle);
    final gap = Offset(
      tester.getRect(find.byTooltip('Minimalizovat okno')).left - 6,
      today.dy,
    );
    await doubleTap(today);
    await doubleTap(tester.getCenter(find.text('Měsíc')));
    expect(platform.count('maximize'), 0);

    await tester.dragFrom(gap, const Offset(70, 0));
    expect(platform.count('startDragging'), 1);
    await doubleTap(period);
    expect(platform.count('maximize'), 1);
    final restore = find.byTooltip('Obnovit velikost okna');
    expect(tester.getSemantics(restore).tooltip, 'Obnovit velikost okna');
    final frame = find.byType(DragToResizeArea);
    expect(tester.widget<DragToResizeArea>(frame).enableResizeEdges, isEmpty);
    await doubleTap(gap);
    expect(platform.count('unmaximize'), 1);
    final maximize = find.byTooltip('Maximalizovat okno');
    expect(tester.getSemantics(maximize).tooltip, 'Maximalizovat okno');

    const edge = Offset(1438, 450);
    await tester.dragFrom(edge, const Offset(-45, 0));
    expect(platform.calls.last.method, 'startResizing');
    expect(platform.calls.last.arguments['resizeEdge'], 'right');
    final resize = tester.widget<DragToResizeArea>(frame);
    expect(resize.resizeEdgeSize, 4);
    expect(resize.enableResizeEdges, isNull);
    platform.fullScreen = true;
    await platform.emit('enter-full-screen');
    await tester.pumpAndSettle();
    await tester.dragFrom(edge, const Offset(-45, 0));
    expect(platform.count('startResizing'), 1);

    final minimize = find.byTooltip('Minimalizovat okno');
    expect(tester.getSemantics(minimize).tooltip, 'Minimalizovat okno');
    await tester.tap(minimize);
    expect(platform.count('minimize'), 1);
  });

  testWidgets('renders and validates the Czech first-run form', (tester) async {
    await _size(tester);
    (Uri, String, String)? account;
    await _paint(
      tester,
      AccountScreen(
        connect: (url, username, password) async {
          account = (url, username, password);
        },
      ),
    );
    expect(find.text('Připojit kalendář'), findsOneWidget);
    await _shot(tester, 'account');
    await tester.tap(find.text('Připojit'));
    await tester.pumpAndSettle();
    expect(find.text('Zadejte heslo'), findsOneWidget);
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), _local.toString());
    await tester.enterText(fields.at(1), 'lokální-test');
    await tester.enterText(fields.at(2), 'test-only');
    EditableText password() => tester.widget(find.byType(EditableText).last);
    expect(password().obscureText, isTrue);
    password().controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pumpAndSettle();
    final value = password().controller.value;
    final height = tester.getSize(fields.at(2)).height;
    await tester.tap(find.byTooltip('Zobrazit heslo'));
    await tester.pumpAndSettle();
    expect(password().obscureText, isFalse);
    expect(password().controller.value, value);
    expect(password().focusNode.hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(tester.getSize(fields.at(2)).height, height);
    await tester.tap(find.byTooltip('Skrýt heslo'));
    await tester.pumpAndSettle();
    expect(password().obscureText, isTrue);
    await _press(tester, LogicalKeyboardKey.tab);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(password().obscureText, isFalse);
    await _press(tester, LogicalKeyboardKey.space);
    expect(password().obscureText, isTrue);
    expect(account, isNull);
    await tester.showKeyboard(fields.at(2));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(account, (_local, 'lokální-test', 'test-only'));
  });

  testWidgets('shows the English UI at the minimum desktop size', (
    tester,
  ) async {
    await _size(tester, const Size(640, 480));
    await _paint(tester, screen(), locale: const Locale('en', 'US'));
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('September 2026'), findsOneWidget);
    expect(find.text('Sun'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.tap(find.text(text).hitTestable().last);
    await tester.pumpAndSettle();
  }

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (
      var attempt = 0;
      attempt < 30 && finder.evaluate().isEmpty;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pumpAndSettle();
    }
    expect(finder, findsWidgets);
  }

  Future<void> enterField(
    WidgetTester tester,
    String label,
    String value,
  ) async {
    await tester.enterText(
      find.widgetWithText(TextField, label).hitTestable().last,
      value,
    );
    await tester.pumpAndSettle();
  }

  Future<void> openEditor(WidgetTester tester, String title) async {
    await tester.tap(chip(title).hitTestable().last);
    await tester.pumpAndSettle();
    await tapText(tester, 'Upravit událost');
  }

  Future<void> selectReminder(WidgetTester tester, String name) async {
    await tapText(tester, 'Přidat připomenutí');
    await tapText(tester, 'Na začátku události');
    await tapText(tester, name);
  }

  Future<void> openPicker(WidgetTester tester, String tooltip) async {
    final button = find.byTooltip(tooltip);
    await tester.ensureVisible(button);
    await tester.tap(button, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
  }

  final timeDialog = find.byType(TimePickerDialog);
  final clockDial = find.descendant(
    of: timeDialog,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is GestureDetector &&
          widget.onTapUp != null &&
          widget.child is CustomPaint,
    ),
  );
  final datePicker = find.byType(CalendarDatePicker);
  Finder pickerDay(String number) =>
      find.descendant(of: datePicker, matching: find.text(number));

  for (final (points, size) in [
    (12.0, const Size(1440, 900)),
    (18.0, const Size(1440, 900)),
    (24.0, const Size(640, 480)),
  ]) {
    testWidgets(
      'a new event accepts typed and picked dates and times at ${points.toInt()} pt',
      (tester) async {
        await _size(tester, size);
        final preferences = ValueNotifier(
          const CalendarPreferences({'firstWeekday': 'saturday'}),
        );
        addTearDown(preferences.dispose);
        final saved = <EventDraft>[];
        await _paint(
          tester,
          screen(
            now: DateTime.utc(2026, 12, 1, 9),
            editing: CalendarEditing(
              create: (draft) async => saved.add(draft),
              update: canEdit.update,
              saveDefaults: canEdit.saveDefaults,
            ),
          ),
          locale: const Locale('en'),
          desktop: DesktopAppearance(
            family: feedbackDesktop.family,
            points: points,
            timeLocale: feedbackDesktop.timeLocale,
          ),
          preferences: preferences,
        );
        await control(tester, LogicalKeyboardKey.keyN);
        await enterField(tester, 'Title', 'Lunch');
        await tapText(tester, 'Edit Details');

        Finder field(String label) => find.widgetWithText(TextField, label);
        TextEditingController input(String label) =>
            tester.widget<TextField>(field(label)).controller!;
        bool focused(String label) => tester
            .widget<EditableText>(
              find.descendant(
                of: field(label),
                matching: find.byType(EditableText),
              ),
            )
            .focusNode
            .hasFocus;
        final dateTop = tester.getTopLeft(field('Start date')).dy;
        expect(
          tester.getTopLeft(field('Start time')).dy,
          points < 24 ? dateTop : greaterThan(dateTop),
        );

        await tester.ensureVisible(field('Start date'));
        await enterField(tester, 'Start date', '2026-12-03');
        for (final label in ['Start time', 'End date', 'End time']) {
          await _press(tester, LogicalKeyboardKey.tab);
          expect(focused(label), isTrue);
        }
        await openPicker(tester, 'Choose start date');
        expect(
          tester.widget<CalendarDatePicker>(datePicker).initialDate,
          DateTime.utc(2026, 12, 3),
        );
        final headers = find.descendant(
          of: datePicker,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                RegExp(r'^[A-Z]$').hasMatch(widget.data ?? ''),
          ),
        );
        expect(tester.widgetList<Text>(headers).map((text) => text.data), [
          'S',
          'S',
          'M',
          'T',
          'W',
          'T',
          'F',
        ]);
        expect(
          tester.getCenter(pickerDay('1')).dx,
          closeTo(tester.getCenter(headers.at(3)).dx, 0.1),
        );
        await tester.tap(pickerDay('4'), kind: PointerDeviceKind.mouse);
        await _press(tester, LogicalKeyboardKey.escape);
        expect(input('Start date').text, '2026-12-03');
        expect(focused('End time'), isTrue);
        expect(datePicker, findsNothing);
        expect(find.byType(EventEditor), findsOneWidget);

        await openPicker(tester, 'Choose end date');
        await tapText(tester, 'December 2026');
        expect(find.text('2026').hitTestable(), findsOneWidget);
        await tapText(tester, '2027');
        await tapText(tester, 'December 2027');
        expect(find.text('2027').hitTestable(), findsOneWidget);
        await tapText(tester, 'December 2027');
        await tester.tap(pickerDay('5'), kind: PointerDeviceKind.mouse);
        await tapText(tester, 'Done');
        expect(input('End date').text, '5. 12. 2027');
        expect(focused('End date'), isTrue);

        await tester.ensureVisible(field('Start time'));
        await enterField(tester, 'Start time', '0935');
        await _press(tester, LogicalKeyboardKey.tab);
        expect(focused('End date'), isTrue);
        await openPicker(tester, 'Choose start time');
        expect(
          tester.widget<TimePickerDialog>(timeDialog).initialTime,
          const TimeOfDay(hour: 9, minute: 35),
        );
        expect(
          MediaQuery.alwaysUse24HourFormatOf(tester.element(timeDialog)),
          isTrue,
        );
        final center = tester.getCenter(clockDial);
        await tester.tapAt(
          center + const Offset(0, 90),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tester.tapAt(
          center + const Offset(-90, 0),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await tapText(tester, 'Done');
        expect(input('Start time').text, '18:45');
        expect(focused('Start time'), isTrue);
        await _press(tester, LogicalKeyboardKey.tab);
        expect(focused('End date'), isTrue);

        await control(tester, LogicalKeyboardKey.keyS);
        expect(saved.single.times.start, DateTime.utc(2026, 12, 3, 18, 45));
        expect(saved.single.times.end, DateTime.utc(2027, 12, 5, 10, 30));
      },
    );
  }

  testWidgets(
    'Czech pickers use 12-hour time and keep the all-day end date inclusive',
    (tester) async {
      await _size(tester, const Size(640, 760));
      final cal = _sample().calendars.firstWhere(
        (calendar) => calendar.writable,
      );
      final saved = <EventDraft>[];
      final preferences = ValueNotifier(
        const CalendarPreferences({'firstWeekday': 'saturday'}),
      );
      addTearDown(preferences.dispose);
      await _paint(
        tester,
        Scaffold(
          body: EventEditor(
            initial: EventDraft(
              calendar: cal.href,
              times: EventTimes(
                DateTime.utc(2026, 12, 1, 14),
                DateTime.utc(2026, 12, 5, 16, 30),
                allDay: false,
              ),
              title: 'Volno',
            ),
            zone: prague,
            calendars: [cal],
            save: (draft) async {
              saved.add(draft);
              return false;
            },
          ),
        ),
        desktop: const DesktopAppearance(points: 24, timeLocale: 'en_US.UTF-8'),
        preferences: preferences,
      );
      await tester.ensureVisible(find.widgetWithText(TextField, 'Čas konce'));
      await enterField(tester, 'Čas konce', '');
      await openPicker(tester, 'Vybrat čas konce');
      final timeContext = tester.element(timeDialog);
      expect(Localizations.localeOf(timeContext), const Locale('cs'));
      expect(
        MaterialLocalizations.of(timeContext).timePickerHourModeAnnouncement,
        contains('hodin'),
      );
      expect(
        tester.widget<TimePickerDialog>(timeDialog).initialTime,
        const TimeOfDay(hour: 16, minute: 30),
      );
      expect(tester.getSize(clockDial).aspectRatio, closeTo(1, 0.05));
      Color? periodColor(String label) =>
          tester.widget<Text>(find.text(label)).style?.color;
      expect(periodColor('PM'), Colors.white);
      expect(periodColor('AM'), ink);
      await tapText(tester, 'AM');
      expect(periodColor('AM'), Colors.white);
      expect(periodColor('PM'), ink);
      await tapText(tester, 'Hotovo');
      await control(tester, LogicalKeyboardKey.keyS);
      expect(saved.single.times.end, DateTime.utc(2026, 12, 5, 4, 30));

      await tester.ensureVisible(find.text('Celý den'));
      await tapText(tester, 'Celý den');

      expect(find.byTooltip('Vybrat čas začátku'), findsNothing);
      expect(find.byTooltip('Vybrat čas konce'), findsNothing);
      expect(find.byTooltip('Vybrat datum začátku'), findsOneWidget);
      await tester.ensureVisible(find.widgetWithText(TextField, 'Datum konce'));
      await enterField(tester, 'Datum konce', '');
      await openPicker(tester, 'Vybrat datum konce');
      expect(
        tester.widget<CalendarDatePicker>(datePicker).initialDate,
        DateTime.utc(2026, 12, 5),
      );
      expect(
        tester.getCenter(pickerDay('1')).dx,
        closeTo(
          tester
              .getCenter(
                find.descendant(of: datePicker, matching: find.text('Ú')),
              )
              .dx,
          0.1,
        ),
      );
      await tester.tap(pickerDay('2'), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await tapText(tester, 'Hotovo');
      await control(tester, LogicalKeyboardKey.keyS);
      expect(saved, hasLength(2));
      expect(saved.last.times.allDay, isTrue);
      expect(saved.last.times.end, DateTime.utc(2026, 12, 3));
    },
  );

  testWidgets('quick add handles empty month dates and snapped week slots', (
    tester,
  ) async {
    await _size(tester);
    final created = <EventDraft>[];
    await _paint(
      tester,
      screen(
        editing: CalendarEditing(
          create: (draft) async => created.add(draft),
          update: (_, _, _, _) async {},
          saveDefaults: (_, _) async {},
          lastCalendar: _local.resolve('work/'),
          defaults: ([], [const EventAlarm.before(Duration(hours: 15))]),
        ),
      ),
    );
    final month = tester.getRect(find.byType(MonthView));
    final column = month.width / 7;
    final row = (month.height - 38) / 6;
    final empty = Offset(
      month.left + column * 6.7,
      month.top + 38 + row * 5.65,
    );
    await tester.tapAt(empty);
    await tester.pumpAndSettle();
    expect(find.byType(QuickAdd), findsOneWidget);
    expect(find.text('Práce').hitTestable(), findsOneWidget);
    expect(find.text('Rodina').hitTestable(), findsNothing);
    await enterField(tester, 'Název', 'Výlet na kole');
    await _shot(tester, 'quick-add-month');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(created.single.times.allDay, isTrue);
    expect(
      created.single.times.end.difference(created.single.times.start).inDays,
      1,
    );
    expect(created.single.alarms.single.before, const Duration(hours: 15));
    expect(created.single.calendar, _local.resolve('work/'));

    await tester.dragFrom(
      empty.translate(-3 * column, -row),
      Offset(column * 2, row),
    );
    await tester.pumpAndSettle();
    await enterField(tester, 'Název', 'Celodenní výběr');
    await tapText(tester, 'Uložit událost');
    expect(
      created.last.times.end.difference(created.last.times.start).inDays,
      greaterThan(2),
    );

    await _press(
      tester,
      LogicalKeyboardKey.digit2,
      modifier: LogicalKeyboardKey.altLeft,
    );
    final week = tester.getRect(find.byType(WeekView));
    final nine = tester.getTopLeft(find.text('09:00').hitTestable().first);
    final slot = Offset(week.right - 55, nine.dy + 34);
    await tester.tapAt(slot);
    await tester.pumpAndSettle();
    await enterField(tester, 'Název', 'Krátká porada');
    await _shot(tester, 'quick-add-week');
    await tapText(tester, 'Uložit událost');
    expect(created.last.times.start.hour, 9);
    expect(created.last.times.start.minute, 30);
    expect(
      created.last.times.end.difference(created.last.times.start).inMinutes,
      30,
    );

    await tester.dragFrom(
      slot,
      const Offset(0, 80),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await enterField(tester, 'Název', 'Delší výběr');
    await tapText(tester, 'Uložit událost');
    expect(
      created.last.times.end.difference(created.last.times.start).inMinutes,
      greaterThan(30),
    );

    await _press(
      tester,
      LogicalKeyboardKey.keyN,
      modifier: LogicalKeyboardKey.controlLeft,
    );
    expect(find.byType(QuickAdd), findsOneWidget);
    await tapText(tester, 'Upravit podrobnosti');
    expect(find.byType(EventEditor), findsOneWidget);
    await tapText(tester, 'Zrušit');
  });

  testWidgets(
    'timed and all-day editors keep draft fields and configure reminders',
    (tester) async {
      await _size(tester);
      EventDraft? created;
      var attempts = 0;
      await _paint(
        tester,
        screen(
          editing: CalendarEditing(
            create: (draft) async {
              if (attempts++ == 0) throw CalendarError.network;
              created = draft;
            },
            update: (_, _, _, _) async {},
            saveDefaults: (_, _) async {},
          ),
        ),
      );
      await tester.tap(find.byTooltip('Nová událost (Ctrl+N)'));
      await tester.pumpAndSettle();
      await enterField(tester, 'Název', 'Čaj s Terezou');
      await tapText(tester, 'Upravit podrobnosti');
      await enterField(tester, 'Místo', 'Petřín');
      await enterField(tester, 'Čas začátku', '14:00');
      await enterField(tester, 'Čas konce', '15:15');
      await _shot(tester, 'editor-timed');
      await tapText(tester, 'Přidat připomenutí');
      await tapText(tester, 'Na začátku události');
      await _shot(tester, 'reminders-presets');
      await tapText(tester, 'Vlastní předstih');
      await enterField(tester, 'Počet', '47');
      await _shot(tester, 'reminders-custom');
      await tapText(tester, 'Hotovo');
      await tapText(tester, 'Hotovo');
      expect(
        find.text('Server je nedostupný. Změny vyžadují připojení.'),
        findsOneWidget,
      );
      expect(find.text('Čaj s Terezou'), findsOneWidget);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      await _shot(tester, 'editor-all-day');
      await selectReminder(tester, 'Počet dní předem v určitý čas');
      await _shot(tester, 'reminders-all-day');
      await tapText(tester, 'Hotovo');
      await tapText(tester, 'Hotovo');
      expect(created?.title, 'Čaj s Terezou');
      expect(created?.location, 'Petřín');
      expect(created?.times.allDay, isTrue);
      expect(created?.alarms.map((alarm) => alarm.before), [
        const Duration(minutes: 47),
        const Duration(hours: 15),
      ]);
    },
  );

  for (final (label, key) in [
    ('close button', null),
    ('Ctrl+Q', LogicalKeyboardKey.keyQ),
    ('Ctrl+W', LogicalKeyboardKey.keyW),
  ]) {
    testWidgets('$label flushes deletes and waits for active writes', (
      tester,
    ) async {
      await _size(tester);
      final platform = _WindowChannel();
      final screenKey = GlobalKey<CalendarScreenState>();
      final window = DesktopWindow()
        ..flushPendingDeletes = () =>
            screenKey.currentState!.flushPendingDeletes();
      final delete = Completer<void>();
      final active = Completer<void>();
      var stagedDeletes = 0;
      await _paint(
        tester,
        screen(
          key: screenKey,
          editing: CalendarEditing(
            create: (_) async {},
            update: (_, patch, _, _) {
              expect(patch, isNull);
              stagedDeletes++;
              return window.trackWrite(delete.future);
            },
            saveDefaults: (_, _) async {},
          ),
        ),
        window: window,
      );
      await openEditor(tester, 'Týdenní porada');
      await tapText(tester, 'Smazat událost');
      await tapText(tester, 'Jen tuto událost');
      expect(stagedDeletes, 0);

      unawaited(window.trackWrite(active.future));
      if (key == null) {
        await tester.tap(find.byTooltip('Zavřít okno (Ctrl+Q)'));
      } else {
        await control(tester, key);
      }
      await tester.pump();
      expect(platform.count('close'), 1);
      expect(stagedDeletes, 1);
      await platform.emit('close');
      await tester.pump();
      expect(platform.count('destroy'), 0);

      delete.complete();
      await tester.pumpAndSettle();
      expect(platform.count('destroy'), 0);
      active.complete();
      await tester.pumpAndSettle();
      expect(platform.count('destroy'), 1);
      await platform.emit('close');
      await tester.pump();
      expect(platform.count('destroy'), 1);
    });
  }

  testWidgets('Ctrl+W closes an open editor before the window', (tester) async {
    await _size(tester);
    final platform = _WindowChannel();
    await _paint(tester, screen(editing: canEdit), window: DesktopWindow());
    await openEditor(tester, 'Týdenní porada');
    expect(find.byType(EventEditor), findsOneWidget);
    await control(tester, LogicalKeyboardKey.keyW);
    await tester.pumpAndSettle();
    expect(find.byType(EventEditor), findsNothing);
    expect(platform.count('close'), 0);
    await control(tester, LogicalKeyboardKey.keyW);
    await tester.pump();
    expect(platform.count('close'), 1);
  });

  testWidgets('closing the window asks before an editor draft is lost', (
    tester,
  ) async {
    await _size(tester);
    final platform = _WindowChannel();
    await _paint(tester, screen(editing: canEdit), window: DesktopWindow());
    await openEditor(tester, 'Týdenní porada');
    await enterField(tester, 'Název', 'Porada týmu');
    await platform.emit('close');
    await tester.pumpAndSettle();
    expect(find.text('Zahodit změny této události?'), findsOneWidget);
    await tapText(tester, 'Pokračovat v úpravách');
    expect(find.byType(EventEditor), findsOneWidget);
    expect(platform.count('destroy'), 0);

    await platform.emit('close');
    await tester.pumpAndSettle();
    await tapText(tester, 'Zahodit moje změny');
    expect(platform.count('destroy'), 1);
  });

  testWidgets(
    'a failed delete keeps the window open for another close request',
    (tester) async {
      await _size(tester);
      final platform = _WindowChannel();
      final screenKey = GlobalKey<CalendarScreenState>();
      final window = DesktopWindow()
        ..flushPendingDeletes = () =>
            screenKey.currentState!.flushPendingDeletes();
      await _paint(
        tester,
        screen(
          key: screenKey,
          editing: CalendarEditing(
            create: (_) async {},
            update: (_, _, _, _) =>
                window.trackWrite(Future.error(CalendarError.network)),
            saveDefaults: (_, _) async {},
          ),
        ),
        window: window,
      );
      await openEditor(tester, 'Týdenní porada');
      await tapText(tester, 'Smazat událost');
      await tapText(tester, 'Jen tuto událost');
      await platform.emit('close');
      await tester.pumpAndSettle();
      expect(platform.count('destroy'), 0);
      expect(chip('Týdenní porada'), findsWidgets);
      await platform.emit('close');
      await tester.pumpAndSettle();
      expect(platform.count('destroy'), 1);
    },
  );

  testWidgets('closing waits for a reply that is still being sent', (
    tester,
  ) async {
    await _size(tester);
    final platform = _WindowChannel();
    final sending = Completer<bool>();
    await _paint(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: OutlinedButton(
            onPressed: () => editDialog<ReplyOutcome>(
              context,
              ReplyDialog(
                recipient: 'organizer@example.invalid',
                initial: ReplyDelivery.smtp,
                run: (_) => sending.future,
              ),
            ),
            child: const Text('Open reply'),
          ),
        ),
      ),
      locale: const Locale('en'),
      window: DesktopWindow(),
    );
    await tester.tap(find.text('Open reply'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Send by SMTP'));
    await tester.pump();
    await platform.emit('close');
    await tester.pump();
    expect(platform.count('destroy'), 0);
    sending.complete(true);
    await tester.pumpAndSettle();
    expect(platform.count('destroy'), 1);
  });

  testWidgets('a repeat change that drops changed occurrences asks first', (
    tester,
  ) async {
    await _size(tester);
    final attempts = <Set<String>?>[];
    var detached = {'first', 'second'};
    await _paint(
      tester,
      screen(
        editing: CalendarEditing(
          create: (_) async {},
          update: (_, patch, _, _) async {
            final confirmed = patch!.dropDetached;
            attempts.add(confirmed);
            if (confirmed.length != detached.length ||
                !confirmed.containsAll(detached)) {
              throw DetachedOccurrences(detached);
            }
          },
          saveDefaults: (_, _) async {},
        ),
      ),
    );
    await openEditor(tester, 'Týdenní porada');
    await enterField(tester, 'Název', 'Porada týmu');
    await tapText(tester, 'Hotovo');
    await tapText(tester, 'Všechny události');
    expect(
      find.text(
        '2 upravené výskyty už neodpovídají novému opakování a budou odstraněny.',
      ),
      findsOneWidget,
    );
    // Another client detaches one more while the question is open.
    detached = {'first', 'second', 'third'};
    await tapText(tester, 'Odstranit a uložit');
    expect(
      find.text(
        '3 upravené výskyty už neodpovídají novému opakování a budou odstraněny.',
      ),
      findsOneWidget,
    );
    await tapText(tester, 'Odstranit a uložit');
    expect(attempts, [
      <String>{},
      {'first', 'second'},
      {'first', 'second', 'third'},
    ]);
    expect(find.byType(EventEditor), findsNothing);
  });

  testWidgets(
    'recurring editor asks scope and conflict, and deletion can be undone or flushed',
    (tester) async {
      await _size(tester);
      final key = GlobalKey<CalendarScreenState>();
      final writes = <(String, bool, String?)>[];
      await _paint(
        tester,
        screen(
          key: key,
          editing: CalendarEditing(
            create: (_) async {},
            update: (_, patch, scope, overwrite) async {
              writes.add((scope.name, overwrite, patch?.after.title));
              if (patch != null && !overwrite) throw const ResourceConflict();
            },
            saveDefaults: (_, _) async {},
          ),
        ),
      );
      await openEditor(tester, 'Týdenní porada');
      expect(find.text('Týdně'), findsOneWidget);
      expect(find.text('Počet opakování'), findsWidgets);
      await _shot(tester, 'editor-recurring');
      await enterField(tester, 'Název', 'Porada týmu');
      await tapText(tester, 'Hotovo');
      await _shot(tester, 'recurrence-scope');
      await tapText(tester, 'Jen tuto událost');
      await _shot(tester, 'conflict');
      await tapText(tester, 'Přepsat');
      expect(writes, [
        ('only', false, 'Porada týmu'),
        ('only', true, 'Porada týmu'),
      ]);

      await openEditor(tester, 'Týdenní porada');
      await tapText(tester, 'Smazat událost');
      await tapText(tester, 'Všechny události');
      expect(find.text('Událost smazána'), findsOneWidget);
      expect(chip('Týdenní porada'), findsNothing);
      await _shot(tester, 'undo');
      await tapText(tester, 'Zpět');
      expect(chip('Týdenní porada'), findsWidgets);
      expect(writes, hasLength(2));

      await openEditor(tester, 'Týdenní porada');
      await tapText(tester, 'Smazat událost');
      await tapText(tester, 'Tuto a následující');
      expect(await key.currentState!.flushPendingDeletes(), isTrue);
      await tester.pumpAndSettle();
      expect(writes.last, ('following', false, null));

      await openEditor(tester, 'Týdenní porada');
      await tapText(tester, 'Smazat událost');
      await tapText(tester, 'Jen tuto událost');
      expect(writes, hasLength(3));
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(writes.last, ('only', false, null));

      await tester.tap(chip('Den české státnosti').hitTestable().first);
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Událost je v kalendáři pouze pro čtení. Nelze ji upravit ani smazat.',
        ),
        findsOneWidget,
      );
      expect(find.text('Upravit událost'), findsNothing);
      await _shot(tester, 'read-only');
    },
  );
  testWidgets('moves events by date in month and by half hour in week', (
    tester,
  ) async {
    await _size(tester);
    final moves = <EventDraft>[];
    await _paint(
      tester,
      screen(
        editing: CalendarEditing(
          create: (_) async {},
          update: (_, patch, _, _) async => moves.add(patch!.after),
          saveDefaults: (_, _) async {},
        ),
      ),
    );
    Future<void> dragFromEvent(String title, Offset target) async {
      final from = tester.getCenter(chip(title).hitTestable().first);
      final drag = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(25, 0));
      await tester.pump();
      await drag.moveTo(target);
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
    }

    final month = tester.getRect(find.byType(MonthView));
    final cell = month.width / 7;
    final row = (month.height - 38) / 6;
    await dragFromEvent(
      'Konzultace k rozpočtu',
      Offset(month.left + cell * 5.5, month.top + 38 + row * 3.5),
    );
    expect(moves, isEmpty);
    expect(find.text('Přesun události čeká na uložení'), findsOneWidget);
    await _shot(tester, 'move-undo');
    await tapText(tester, 'Zpět');
    await tester.pump(const Duration(seconds: 7));
    expect(moves, isEmpty);
    await dragFromEvent(
      'Konzultace k rozpočtu',
      Offset(month.left + cell * 5.5, month.top + 38 + row * 3.5),
    );
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(moves.single.times.start, DateTime.utc(2026, 9, 26, 14));
    expect(moves.single.times.end, DateTime.utc(2026, 9, 26, 15));

    await _press(
      tester,
      LogicalKeyboardKey.digit2,
      modifier: LogicalKeyboardKey.altLeft,
    );
    final week = tester.getRect(find.byType(WeekView));
    final nine = tester.getTopLeft(find.text('09:00').hitTestable().first);
    await dragFromEvent(
      'Konzultace k rozpočtu',
      Offset(week.right - 55, nine.dy + 34),
    );
    expect(moves, hasLength(1));
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(moves, hasLength(2));
    expect(moves.last.times.start, DateTime.utc(2026, 9, 20, 9, 30));
    expect(moves.last.times.end, DateTime.utc(2026, 9, 20, 10, 30));
  });
  testWidgets('saves separate default reminders at the minimum window size', (
    tester,
  ) async {
    await _size(tester, const Size(640, 480));
    (List<EventAlarm>, List<EventAlarm>)? saved;
    await _paint(
      tester,
      screen(
        editing: CalendarEditing(
          create: (_) async {},
          update: (_, _, _, _) async {},
          saveDefaults: (timed, allDay) async {
            saved = (timed, allDay);
          },
          defaults: ([const EventAlarm.before(Duration(minutes: 30))], []),
        ),
      ),
    );
    await _press(tester, LogicalKeyboardKey.f10);
    await tapText(tester, 'Nastavení');
    final reminders = find.text('Výchozí připomenutí');
    await tester.scrollUntilVisible(reminders, 150);
    await tapText(tester, 'Výchozí připomenutí');
    expect(find.text('30 minut předem'), findsOneWidget);
    final buttons = find.text('Přidat připomenutí').hitTestable();
    await tester.tap(buttons.last);
    await tester.pumpAndSettle();
    await tapText(tester, 'Na začátku události');
    final allDayChoice = find.text('Počet dní předem v určitý čas');
    expect(allDayChoice, findsOneWidget);
    await tester.ensureVisible(allDayChoice);
    await tester.pumpAndSettle();
    await tapText(tester, 'Počet dní předem v určitý čas');
    await tapText(tester, 'Hotovo');
    expect(find.text('1 den předem v 09:00'), findsOneWidget);
    await tester.tap(find.text('Přidat připomenutí').hitTestable().last);
    await tester.pumpAndSettle();
    await tapText(tester, 'Na začátku události');
    final onDay = find.text('V den události v určitý čas');
    await tester.ensureVisible(onDay);
    await tester.pumpAndSettle();
    await tapText(tester, 'V den události v určitý čas');
    expect(find.text('Počet dní předem'), findsNothing);
    await enterField(tester, 'Čas připomenutí', '8:30');
    await _shot(tester, 'reminders-on-day');
    await tapText(tester, 'Hotovo');
    expect(find.text('V den události v 08:30'), findsOneWidget);
    await tapText(tester, 'Hotovo');
    expect(saved?.$1.single.before, const Duration(minutes: 30));
    expect(saved?.$2.map((alarm) => alarm.before), [
      const Duration(hours: 15),
      const Duration(hours: -8, minutes: -30),
    ]);
  });
  for (final points in [12.0, 18.0]) {
    for (final full in [false, true]) {
      final tag = '${points.toInt()}pt-${full ? 'full' : 'min'}';
      testWidgets('mixed desktop locales at $tag', (tester) async {
        await _size(
          tester,
          full ? const Size(1440, 1020) : const Size(640, 480),
        );
        final prefs = ValueNotifier(
          const CalendarPreferences({'weekNumbers': 'true'}),
        );
        addTearDown(prefs.dispose);
        EventDraft? created;
        await _paint(
          tester,
          screen(
            now: full ? DateTime.utc(2026, 11, 30, 11) : null,
            editing: CalendarEditing(
              create: (draft) async => created = draft,
              update: (_, _, _, _) async {},
              saveDefaults: (_, _) async {},
              defaults: (
                [
                  const EventAlarm.before(Duration(minutes: 30)),
                  const EventAlarm.before(Duration(days: 3)),
                ],
                [],
              ),
            ),
          ),
          locale: null,
          desktop: DesktopAppearance(
            points: points,
            family: _fontName,
            messages: 'en_GB.UTF-8',
            timeLocale: 'cs_CZ.UTF-8',
            firstWeekday: DateTime.monday,
            minimumDays: 4,
          ),
          preferences: prefs,
          savePreferences: _storeIn(prefs),
        );
        expect(find.text('Today'), findsOneWidget);
        final month = find.byType(MonthView);
        expect(
          find.descendant(of: month, matching: find.text('Po')),
          findsOneWidget,
        );
        expect(find.byType(WeekNumber), findsNWidgets(full ? 12 : 6));
        expect(
          Theme.of(tester.element(month)).textTheme.bodyMedium?.fontFamily,
          _fontName,
        );
        expect(
          MediaQuery.textScalerOf(tester.element(month)).scale(14),
          closeTo(points * 4 / 3, 0.001),
        );
        if (points == 18 && !full) {
          final title = monthTitleLines('Týdenní porada').hitTestable();
          expect(title, findsWidgets);
          for (final paragraph in tester.renderObjectList<RenderParagraph>(
            title,
          )) {
            expect(paragraph.maxLines, 1);
            expect(paragraph.didExceedMaxLines, isTrue);
          }
        }
        await _shot(tester, 'month-$tag');

        await _press(
          tester,
          LogicalKeyboardKey.digit2,
          modifier: LogicalKeyboardKey.altLeft,
        );
        expect(find.text('Po ${full ? '30' : '14'}'), findsOneWidget);
        expect(
          hourTick(full ? '12:00' : '11:00').hitTestable(),
          findsOneWidget,
        );
        if (full) {
          const weekTitle = 'Week 49 · 30. 11. – 6. 12.';
          final heading = find.descendant(
            of: periodTitle,
            matching: find.byType(RichText),
          );
          final title = tester.widget<Text>(periodTitle);
          expect(title.data, startsWith(weekTitle));
          expect(title.semanticsLabel, '$weekTitle 2026');
          final paragraph = tester.renderObject<RenderParagraph>(heading);
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(
            paragraph
                .getBoxesForSelection(
                  TextSelection(
                    baseOffset: 18,
                    extentOffset: title.data!.length,
                  ),
                )
                .isNotEmpty,
            isTrue,
          );
        }
        await _shot(tester, 'week-$tag');

        await _press(
          tester,
          LogicalKeyboardKey.keyN,
          modifier: LogicalKeyboardKey.controlLeft,
        );
        await enterField(tester, 'Title', 'Coffee with Tereza');
        await _shot(tester, 'quick-add-$tag');
        await tapText(tester, 'Edit Details');
        final editor = find.byType(EventEditor);
        final fields = find.descendant(
          of: editor,
          matching: find.byType(TextField),
        );
        final title = fields.first;
        final notes = fields.last;
        final scroll = find
            .descendant(
              of: editor,
              matching: find.byType(SingleChildScrollView),
            )
            .first;
        expect(
          tester.getTopLeft(title).dy - tester.getTopLeft(scroll).dy,
          greaterThanOrEqualTo(12),
        );
        expect(
          tester.widget<TextField>(fields.at(2)).controller?.text,
          full ? '30. 11. 2026' : '16. 9. 2026',
        );
        await _shot(tester, 'editor-top-$tag');
        await tester.ensureVisible(notes);
        await tester.pumpAndSettle();
        expect(
          tester.getBottomRight(notes).dy,
          lessThan(tester.getTopLeft(find.text('Done')).dy),
        );
        expect(notes.hitTestable(), findsOneWidget);
        final reminder = find.text('Add reminder').hitTestable();
        if (reminder.evaluate().isNotEmpty) {
          final previous = find.text('3 days before');
          expect(
            tester.getTopLeft(reminder).dy,
            greaterThan(tester.getBottomRight(previous).dy + 7),
          );
        }
        await _shot(tester, 'editor-notes-$tag');
        await tester.enterText(notes, 'Bring the calendar notes.');
        await tapText(tester, 'Done');
        expect(created?.notes, 'Bring the calendar notes.');
        expect(created?.times.start.day, full ? 30 : 16);
        if (full) {
          await _press(
            tester,
            LogicalKeyboardKey.comma,
            modifier: LogicalKeyboardKey.controlLeft,
          );
          await _shot(tester, 'settings-$tag');
          await tester.tap(find.byTooltip('Close'));
          await tester.pumpAndSettle();
          await _press(
            tester,
            LogicalKeyboardKey.digit3,
            modifier: LogicalKeyboardKey.altLeft,
          );
          await _shot(tester, 'agenda-expanded-$tag');
          await tester.tap(find.byTooltip('Hide week bar'));
          await tester.pumpAndSettle();
          await _shot(tester, 'agenda-collapsed-$tag');
        }

        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('reminder settings save from the keyboard with a focus ring', (
    tester,
  ) async {
    await _size(tester, const Size(800, 1000));
    final prefs = ValueNotifier(const CalendarPreferences());
    final saved = <Map<String, String>>[];
    addTearDown(prefs.dispose);
    await _paint(
      tester,
      const CalendarSettingsScreen(),
      locale: const Locale('en'),
      desktop: const DesktopAppearance(family: _fontName, points: 18),
      preferences: prefs,
      savePreferences: _storeIn(prefs, saved),
    );
    final reminders = find.byKey(const Key('reminders-enabled'));
    final sound = find.byKey(const Key('reminder-sound'));
    bool focused(Finder finder) {
      final target = tester.element(finder);
      var found = false;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
        element,
      ) {
        if (element == target) found = true;
        return !found;
      });
      return found;
    }

    for (var i = 0; i < 20 && !focused(reminders); i++) {
      await _press(tester, LogicalKeyboardKey.tab);
    }
    expect(focused(reminders), isTrue);
    expect(tester.widget<CalendarToggleTile>(reminders).value, isTrue);
    expect(tester.widget<CalendarToggleTile>(sound).value, isTrue);
    expect(
      find.descendant(of: reminders, matching: find.byType(FocusOutline)),
      findsOneWidget,
    );
    await _shot(tester, 'reminder-settings-18pt');
    await _press(tester, LogicalKeyboardKey.space);
    expect(prefs.value.remindersEnabled, isFalse);
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focused(sound), isTrue);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(prefs.value.reminderSound, isFalse);
    expect(saved, [
      {'remindersEnabled': 'false'},
      {'reminderSound': 'false'},
    ]);
    await _press(tester, LogicalKeyboardKey.space);
    expect(prefs.value.reminderSound, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings and agenda update immediately and retain choices', (
    tester,
  ) async {
    await _size(tester, const Size(640, 480));
    final prefs = ValueNotifier(const CalendarPreferences());
    addTearDown(prefs.dispose);
    await _paint(
      tester,
      screen(),
      locale: null,
      desktop: const DesktopAppearance(
        family: _fontName,
        points: 18,
        textScale: 1.05,
        messages: 'en_GB.UTF-8',
        timeLocale: 'cs_CZ.UTF-8',
        firstWeekday: DateTime.monday,
        minimumDays: 4,
        families: [_fontName, 'Liberation Serif'],
      ),
      preferences: prefs,
      savePreferences: _storeIn(prefs),
    );
    expect(
      MediaQuery.textScalerOf(tester.element(find.byType(MonthView))).scale(14),
      closeTo(25.2, 0.001),
    );
    await _press(
      tester,
      LogicalKeyboardKey.comma,
      modifier: LogicalKeyboardKey.controlLeft,
    );
    expect(find.byType(CalendarSettingsScreen), findsOneWidget);
    await _shot(tester, 'settings-18pt');
    await tester.tap(find.byTooltip('Date and time format'));
    await tester.pumpAndSettle();
    await tapText(tester, 'App language');
    var dates = Dates(tester.element(find.byType(CalendarSettingsScreen)));
    expect(dates.firstWeekday, DateTime.monday);
    expect(dates.shortDate(DateTime.utc(2026, 11, 30)), '11/30/2026');
    await tester.tap(find.byTooltip('First day of the week'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Saturday');
    dates = Dates(tester.element(find.byType(CalendarSettingsScreen)));
    expect(dates.firstWeekday, DateTime.saturday);
    await tester.tap(find.byTooltip('First day of the week'));
    await tester.pumpAndSettle();
    await tapText(tester, 'System');

    await tester.tap(find.byTooltip('Language'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Čeština');
    expect(find.text('Nastavení'), findsOneWidget);
    await tester.scrollUntilVisible(find.byType(Switch).first, 100);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(prefs.value.weekNumbers, isTrue);
    final font = find.byTooltip('Písmo');
    await tester.scrollUntilVisible(font, 100);
    await tester.tap(font);
    await tester.pumpAndSettle();
    await tapText(tester, 'Vlastní');
    final family = find.byTooltip('Rodina písma');
    await tester.scrollUntilVisible(family, 100);
    await tester.tap(family);
    await tester.pumpAndSettle();
    await tapText(tester, 'Liberation Serif');
    expect(prefs.value.fontFamily, 'Liberation Serif');
    final size = find.byTooltip('Velikost písma (body)');
    await tester.scrollUntilVisible(size, 100);
    await tester.tap(size);
    await tester.pumpAndSettle();
    final sixteen = find.text('16');
    await tester.scrollUntilVisible(
      sixteen,
      120,
      scrollable: find.byType(Scrollable).last,
    );
    await tapText(tester, '16');
    expect(prefs.value.fontPoints, 16);
    expect(
      Theme.of(tester.element(find.byType(CalendarSettingsScreen)))
          .textTheme
          .bodyMedium
          ?.fontFamily,
      'Liberation Serif',
    );
    final fontMode = find.byTooltip('Písmo');
    await tester.scrollUntilVisible(fontMode, -100);
    await tester.tap(fontMode);
    await tester.pumpAndSettle();
    await tapText(tester, 'Systémové');
    await tester.tap(find.byTooltip('Zavřít'));
    await tester.pumpAndSettle();
    expect(find.text('Dnes'), findsOneWidget);
    await _press(
      tester,
      LogicalKeyboardKey.digit3,
      modifier: LogicalKeyboardKey.altLeft,
    );
    final strip = find.byKey(const Key('agenda-week-days'));
    expect(strip, findsOneWidget);
    expect(find.textContaining('Týden 38 ·'), findsOneWidget);
    expect(
      find.descendant(of: strip, matching: find.text('Po')),
      findsOneWidget,
    );
    await _shot(tester, 'agenda-expanded-cs');
    await tester.tap(find.descendant(of: strip, matching: find.text('17')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Zítra ·').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('Skrýt lištu týdne'));
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    expect(prefs.value.agendaCollapsed, isTrue);
    await _shot(tester, 'agenda-collapsed-cs');
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(find.textContaining('Týden 39 ·'), findsOneWidget);
    await _press(
      tester,
      LogicalKeyboardKey.digit1,
      modifier: LogicalKeyboardKey.altLeft,
    );
    await _press(
      tester,
      LogicalKeyboardKey.digit3,
      modifier: LogicalKeyboardKey.altLeft,
    );
    expect(strip, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final fallback in ['C', 'POSIX']) {
    testWidgets('Czech UI supplies the time format for $fallback', (
      tester,
    ) async {
      await _size(tester);
      await _paint(
        tester,
        screen(),
        locale: null,
        desktop: DesktopAppearance(
          messages: 'cs_CZ.UTF-8',
          timeLocale: fallback,
          firstWeekday: DateTime.sunday,
        ),
      );
      expect(find.text('Dnes'), findsOneWidget);
      final dates = Dates(tester.element(find.byType(MonthView)));
      expect(dates.firstWeekday, DateTime.monday);
      expect(dates.shortDate(DateTime.utc(2026, 11, 30)), '30. 11. 2026');
    });
  }
  for (final points in [12.0, 18.0]) {
    testWidgets(
      'reminders, scope and conflicts stay operable at ${points.toInt()}pt',
      (tester) async {
        await _size(tester, const Size(640, 480));
        var writes = 0;
        await _paint(
          tester,
          screen(
            editing: CalendarEditing(
              create: (_) async {},
              update: (_, _, _, overwrite) async {
                if (!overwrite) throw const ResourceConflict();
                writes++;
              },
              saveDefaults: (_, _) async {},
            ),
          ),
          desktop: DesktopAppearance(
            points: points,
            family: _fontName,
            timeLocale: 'cs_CZ.UTF-8',
          ),
        );
        await openEditor(tester, 'Týdenní porada');
        await enterField(tester, 'Název', 'Porada');
        final add = find.text('Přidat připomenutí');
        await tester.ensureVisible(add);
        await tester.pumpAndSettle();
        await tapText(tester, 'Přidat připomenutí');
        await _shot(tester, 'reminder-${points.toInt()}pt-min');
        await tapText(tester, 'Hotovo');
        await tapText(tester, 'Hotovo');
        await _shot(tester, 'scope-${points.toInt()}pt-min');
        await tapText(tester, 'Jen tuto událost');
        await _shot(tester, 'conflict-${points.toInt()}pt-min');
        await tapText(tester, 'Přepsat');
        expect(writes, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'calendar management opens with F8 and updates visibility and creation',
    (tester) async {
      await _size(tester);
      final changes = <(Uri, bool)>[];
      await _paint(
        tester,
        screen(
          createCalendar: (name) async => CalendarInfo(
            href: _local.resolve('new/'),
            name: name,
            readOnly: false,
          ),
          setCalendarVisibility: (href, value) async =>
              changes.add((href, value)),
        ),
      );
      await _press(tester, LogicalKeyboardKey.f8);
      final management = find.byType(CalendarManagement);
      expect(management, findsOneWidget);
      final personal = find.descendant(
        of: management,
        matching: find.text('Osobní'),
      );
      await tester.tap(personal);
      await tester.pumpAndSettle();
      expect(changes, [(_local.resolve('personal/'), false)]);
      await enterField(tester, 'Název nového kalendáře', 'Kurzy');
      await tapText(tester, 'Vytvořit kalendář');
      expect(find.text('Kurzy'), findsOneWidget);
      await _shot(tester, 'calendar-management');
    },
  );

  testWidgets('only a day the user picks is marked in the month grid', (
    tester,
  ) async {
    await _size(tester, const Size(1440, 900));
    await _paint(
      tester,
      screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 30, 13, 30)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    final month = find.byType(MonthView);
    final sidebar = find.byKey(const Key('calendar-sidebar'));
    final markedCell = find.descendant(
      of: month,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).color == rule,
      ),
    );
    List<String?> markedDays() => [
      for (final text in tester.widgetList<Text>(
        find.descendant(of: markedCell, matching: find.byType(Text)),
      ))
        text.data,
    ];
    int outlined(Finder scope) => tester
        .widgetList<TextButton>(
          find.descendant(of: scope, matching: find.byType(TextButton)),
        )
        .where(
          (button) =>
              button.child is Text &&
              switch (button.style?.side?.resolve({})) {
                final side? => side != BorderSide.none,
                null => false,
              },
        )
        .length;
    ButtonStyle miniDay(Finder day) => tester
        .widget<TextButton>(
          find.ancestor(of: day, matching: find.byType(TextButton)).first,
        )
        .style!;
    Future<void> tapIn(Finder scope, Finder target) async {
      await tester.tap(find.descendant(of: scope, matching: target));
      await tester.pumpAndSettle();
    }

    final sidebarThirtieth = find.descendant(
      of: sidebar,
      matching: find.text('30'),
    );
    expect(markedDays(), isEmpty);
    expect(miniDay(sidebarThirtieth.last).backgroundColor?.resolve({}), ink);

    void markedVisible() {
      final viewport = tester.getRect(grid(MonthView));
      final cell = tester.getRect(markedCell);
      expect(cell.top, greaterThanOrEqualTo(viewport.top - 0.01));
      expect(cell.bottom, lessThanOrEqualTo(viewport.bottom + 0.01));
    }

    await tapIn(header, find.byIcon(Icons.chevron_right));
    expect(tester.widget<Text>(periodTitle).data, startsWith('Prosinec'));
    expect(markedDays(), isEmpty);
    expect(position(tester, MonthView).pixels, 0);
    expect(outlined(month), 0);
    expect(outlined(sidebar), 0);
    expect(miniDay(sidebarThirtieth.first).backgroundColor?.resolve({}), ink);
    expect(
      miniDay(sidebarThirtieth.last).backgroundColor?.resolve({}),
      isNot(ink),
    );
    await _shot(tester, 'selection-after-navigation');

    await tapIn(month, find.text('15'));
    expect(markedDays(), ['15']);
    expect(outlined(month), 1);
    expect(outlined(sidebar), 1);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(markedDays(), ['16']);
    markedVisible();
    await _shot(tester, 'selection-picked');

    await tapIn(header, find.byIcon(Icons.chevron_right));
    expect(markedDays(), isEmpty);
    expect(position(tester, MonthView).pixels, 0);
    await tapIn(header, find.byIcon(Icons.chevron_left));
    expect(markedDays(), ['16']);
    markedVisible();

    await tapIn(sidebar, find.byIcon(Icons.chevron_right));
    expect(tester.widget<Text>(periodTitle).data, startsWith('Leden'));
    expect(markedDays(), isEmpty);
    expect(outlined(sidebar), 0);
    await tapIn(sidebar, find.text('20'));
    expect(markedDays(), ['20']);
    markedVisible();

    await _press(tester, LogicalKeyboardKey.home);
    expect(markedDays(), isEmpty);
    final viewport = tester.getRect(grid(MonthView));
    expect(
      tester.getRect(todayCell).bottom,
      lessThanOrEqualTo(viewport.bottom + 0.01),
    );

    final pickedToday = find.descendant(
      of: sidebar,
      matching: find.byKey(const Key('mini-picked-today')),
    );
    expect(pickedToday, findsNothing);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(markedDays(), ['1']);
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(markedDays(), ['30']);
    expect(tester.getRect(markedCell), tester.getRect(todayCell));
    markedVisible();
    expect(
      find.descendant(of: pickedToday, matching: find.text('30')),
      findsOneWidget,
    );
    expect(
      tester.getSize(pickedToday).height,
      tester
          .getSize(
            find
                .ancestor(
                  of: sidebarThirtieth.first,
                  matching: find.byType(TextButton),
                )
                .first,
          )
          .height,
    );
    await _shot(tester, 'selection-today');
  });

  testWidgets('remembers a closed sidebar but not an overlay', (tester) async {
    await _size(tester, const Size(1440, 900));
    final prefs = ValueNotifier(const CalendarPreferences());
    addTearDown(prefs.dispose);
    final saved = <Map<String, String>>[];
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await _paint(
        tester,
        screen(
          sample: _monthFeedback(),
          now: DateTime.utc(2026, 11, 30, 13, 30),
        ),
        locale: const Locale('en'),
        desktop: feedbackDesktop,
        preferences: prefs,
        savePreferences: _storeIn(prefs, saved),
      );
    }

    final sidebar = find.byKey(const Key('calendar-sidebar'));
    await open();
    expect(sidebar, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.f9);
    await _press(tester, LogicalKeyboardKey.f9);
    expect(sidebar, findsNothing);
    expect(saved, [
      {'sidebar': 'false'},
    ]);

    await open();
    expect(sidebar, findsNothing);
    expect(legend, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.f9);
    expect(sidebar, findsOneWidget);
    expect(prefs.value.sidebar, isTrue);

    await open();
    expect(sidebar, findsOneWidget);
    tester.view.physicalSize = const Size(640, 900);
    await tester.pumpAndSettle();
    expect(sidebar, findsNothing);
    saved.clear();
    await _press(tester, LogicalKeyboardKey.f9);
    expect(sidebar, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.f9);
    expect(sidebar, findsNothing);
    expect(saved, isEmpty);
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(sidebar, findsOneWidget);
  });

  testWidgets('starts on the view it was left on', (tester) async {
    await _size(tester, const Size(1440, 900));
    final prefs = ValueNotifier(const CalendarPreferences());
    addTearDown(prefs.dispose);
    final saved = <Map<String, String>>[];
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await _paint(
        tester,
        screen(),
        locale: const Locale('en'),
        preferences: prefs,
        savePreferences: _storeIn(prefs, saved),
      );
    }

    await open();
    expect(find.byType(MonthView), findsOneWidget);
    await selectView(tester, LogicalKeyboardKey.digit2);
    expect(saved, [
      {'view': 'week'},
    ]);

    await open();
    expect(find.byType(WeekView), findsOneWidget);
    await control(tester, LogicalKeyboardKey.pageDown);
    expect(find.byType(AgendaView), findsOneWidget);

    await open();
    expect(find.byType(AgendaView), findsOneWidget);
  });

  testWidgets('closing waits for the last view to be saved', (tester) async {
    await _size(tester);
    final platform = _WindowChannel();
    final screenKey = GlobalKey<CalendarScreenState>();
    final window = DesktopWindow()
      ..flushPendingDeletes = () =>
          screenKey.currentState!.flushPendingDeletes();
    final prefs = ValueNotifier(const CalendarPreferences());
    addTearDown(prefs.dispose);
    final store = _storeIn(prefs);
    final saving = Completer<void>();
    await _paint(
      tester,
      screen(key: screenKey),
      preferences: prefs,
      savePreferences: (changes) async {
        await saving.future;
        await store(changes);
      },
      window: window,
    );
    await selectView(tester, LogicalKeyboardKey.digit2);
    await control(tester, LogicalKeyboardKey.pageDown);
    await control(tester, LogicalKeyboardKey.keyQ);
    expect(platform.count('close'), 1);
    expect(platform.count('destroy'), 0);

    saving.complete();
    await tester.pumpAndSettle();
    expect(prefs.value.view, CalendarView.agenda);
    expect(platform.count('destroy'), 1);
  });

  testWidgets('Enter opens quick add on the selected month day', (
    tester,
  ) async {
    await _size(tester, const Size(1440, 900));
    await _paint(
      tester,
      screen(
        sample: _monthFeedback(),
        editing: canEdit,
        now: DateTime.utc(2026, 11, 30, 13, 30),
      ),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    final quickAdd = find.byType(QuickAdd);
    final markedCell = find.descendant(
      of: find.byType(MonthView),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).color == rule,
      ),
    );
    Future<EventTimes> enter() async {
      await _press(tester, LogicalKeyboardKey.enter);
      expect(quickAdd, findsOneWidget);
      return tester.widget<QuickAdd>(quickAdd).draft.times;
    }

    Future<void> dismiss() async {
      await _press(tester, LogicalKeyboardKey.escape);
      expect(quickAdd, findsNothing);
    }

    await _press(tester, LogicalKeyboardKey.arrowLeft);
    final picked = await enter();
    expect(picked.allDay, isTrue);
    expect(picked.start, DateTime.utc(2026, 11, 29));
    expect(picked.end, DateTime.utc(2026, 11, 30));
    final cell = tester.getRect(markedCell);
    final number = tester.getRect(
      find.descendant(of: markedCell, matching: find.byType(TextButton)),
    );
    final panel = tester.getRect(
      find.ancestor(of: quickAdd, matching: find.byType(OutlinedPanel)),
    );
    expect(panel.overlaps(number), isFalse);
    expect(
      (panel.bottom - cell.top).abs() < 5 ||
          (panel.top - number.bottom).abs() < 10,
      isTrue,
    );
    await _shot(tester, 'enter-quick-add');
    await dismiss();

    await _press(tester, LogicalKeyboardKey.home);
    expect((await enter()).start, DateTime.utc(2026, 11, 30));
    await dismiss();

    await selectView(tester, LogicalKeyboardKey.digit2);
    final slot = await enter();
    expect(slot.allDay, isFalse);
    expect(slot.start, DateTime.utc(2026, 11, 30, 14, 30));
    expect(slot.end, DateTime.utc(2026, 11, 30, 15));
    await dismiss();
    await selectView(tester, LogicalKeyboardKey.digit1);

    await tester.tap(
      find.descendant(of: header, matching: find.byIcon(Icons.chevron_right)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(periodTitle).data, startsWith('Prosinec'));
    Focus.of(
      tester.element(find.descendant(of: header, matching: find.text('Today'))),
    ).requestFocus();
    await tester.pump();
    await _press(tester, LogicalKeyboardKey.enter);
    expect(quickAdd, findsNothing);
    expect(tester.widget<Text>(periodTitle).data, startsWith('Listopad'));

    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect((await enter()).start, DateTime.utc(2026, 11, 29));
    await dismiss();
  });

  testWidgets('Enter does nothing in a read-only month', (tester) async {
    await _size(tester, const Size(1440, 900));
    await _paint(
      tester,
      screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 30, 13, 30)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(QuickAdd), findsNothing);
    expect(tester.takeException(), isNull);
  });

  String? focusedEvent() {
    final context = FocusManager.instance.primaryFocus?.context;
    return context?.findAncestorWidgetOfExactType<EventChip>()?.event.title ??
        context?.findAncestorWidgetOfExactType<EventRow>()?.event.title;
  }

  bool focusedOn(Finder target) {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null &&
        find
            .descendant(
              of: find.byElementPredicate((element) => element == context),
              matching: target,
            )
            .evaluate()
            .isNotEmpty;
  }

  String? focusLabel() => FocusManager.instance.primaryFocus?.debugLabel;

  bool buttonFocused(String label) {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null &&
        find
            .descendant(
              of: find.ancestor(
                of: find.text(label),
                matching: find.byWidgetPredicate(
                  (widget) => widget is ButtonStyleButton,
                ),
              ),
              matching: find.byElementPredicate(
                (element) => element == context,
              ),
            )
            .evaluate()
            .isNotEmpty;
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
  }

  Future<void> shiftPress(WidgetTester tester, LogicalKeyboardKey key) =>
      _press(tester, key, modifier: LogicalKeyboardKey.shiftLeft);

  Finder markedMonthCell() => find.descendant(
    of: find.byType(MonthView),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).color == rule,
    ),
  );

  List<String?> markedMonthDays(WidgetTester tester) => [
    for (final text in tester.widgetList<Text>(
      find.descendant(of: markedMonthCell(), matching: find.byType(Text)),
    ))
      text.data,
  ];

  Future<void> paintFeedback(
    WidgetTester tester, {
    CalendarEditing? editing,
    Size size = const Size(1440, 900),
    ValueNotifier<CalendarPreferences>? preferences,
    Future<void> Function(Map<String, String>)? savePreferences,
    CalendarSnapshot? sample,
    void Function(Uri, bool)? toggle,
    VoidCallback? sync,
    String? statusDetail,
    Locale locale = const Locale('en'),
  }) async {
    await _size(tester, size);
    await _paint(
      tester,
      screen(
        sample: sample ?? _monthFeedback(),
        editing: editing,
        now: DateTime.utc(2026, 11, 30, 13, 30),
        toggle: toggle,
        sync: sync,
        statusDetail: statusDetail,
      ),
      locale: locale,
      desktop: feedbackDesktop,
      preferences: preferences,
      savePreferences: savePreferences,
    );
  }

  group('sidebar keyboard focus', () {
    final sidebar = find.byKey(const Key('calendar-sidebar'));
    final toolbar = find.widgetWithIcon(
      IconButton,
      Icons.view_sidebar_outlined,
    );
    final sample = _monthFeedback();
    final unavailable = CalendarInfo(
      href: _local.resolve('unavailable/'),
      name: 'Unavailable',
      available: false,
    );
    final work = CalendarInfo(href: _local.resolve('work/'), name: 'Work');
    final family = CalendarInfo(
      href: _local.resolve('family/'),
      name: 'Family',
      visible: false,
    );
    final personal = sample.calendars.single;
    final snapshot = CalendarSnapshot([
      unavailable,
      personal,
      work,
      family,
    ], sample.resources);

    void expectRowFocus(WidgetTester tester, CalendarInfo calendar) {
      expect(buttonFocused(calendar.name), isTrue, reason: calendar.name);
      final outline = tester.widget<FocusOutline>(
        find.descendant(
          of: find.byKey(ValueKey(calendar.href)),
          matching: find.byType(FocusOutline),
        ),
      );
      expect(outline.enabled, isTrue);
    }

    Finder inSidebar(Finder finder) =>
        find.descendant(of: sidebar, matching: finder);
    final sidebarRing = inSidebar(
      find.byWidgetPredicate(
        (widget) => widget is FocusOutline && widget.enabled,
      ),
    );

    void expectMonthFocus(String day, String month) {
      expect(focusLabel(), 'mini month');
      expect(sidebarRing, findsOneWidget);
      expect(
        find.descendant(of: sidebarRing, matching: find.text(day)),
        findsOneWidget,
        reason: '$day $month',
      );
      expect(inSidebar(find.text(month)), findsOneWidget);
    }

    testWidgets('F9 focuses the month and Enter goes to its cursor', (
      tester,
    ) async {
      await paintFeedback(tester, editing: canEdit, sample: snapshot);
      await _press(tester, LogicalKeyboardKey.f9);
      expectMonthFocus('30', 'Listopad 2026');
      for (final (key, day, month) in [
        (LogicalKeyboardKey.arrowRight, '1', 'Prosinec 2026'),
        (LogicalKeyboardKey.arrowDown, '8', 'Prosinec 2026'),
        (LogicalKeyboardKey.arrowLeft, '7', 'Prosinec 2026'),
        (LogicalKeyboardKey.arrowUp, '30', 'Listopad 2026'),
        (LogicalKeyboardKey.pageDown, '30', 'Prosinec 2026'),
        (LogicalKeyboardKey.pageDown, '30', 'Leden 2027'),
        (LogicalKeyboardKey.pageDown, '28', 'Únor 2027'),
        (LogicalKeyboardKey.pageUp, '28', 'Leden 2027'),
        (LogicalKeyboardKey.home, '30', 'Listopad 2026'),
        (LogicalKeyboardKey.end, '30', 'Listopad 2026'),
      ]) {
        await _press(tester, key);
        expectMonthFocus(day, month);
      }
      expect(tester.widget<Text>(periodTitle).data, startsWith('Listopad'));
      expect(markedMonthDays(tester), isEmpty);

      await _press(tester, LogicalKeyboardKey.arrowRight);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expectMonthFocus('8', 'Prosinec 2026');
      await _shot(tester, 'sidebar-month-focus');
      await _press(tester, LogicalKeyboardKey.enter);
      expect(focusLabel(), 'calendar');
      expect(sidebar, findsOneWidget);
      expect(sidebarRing, findsNothing);
      expect(tester.widget<Text>(periodTitle).data, startsWith('Prosinec'));
      expect(markedMonthDays(tester), ['8']);
      expect(find.byType(QuickAdd), findsNothing);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expect(markedMonthDays(tester), ['9']);

      await _press(tester, LogicalKeyboardKey.f9);
      expectMonthFocus('9', 'Prosinec 2026');
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      await _press(tester, LogicalKeyboardKey.space);
      expect(focusLabel(), 'calendar');
      expect(markedMonthDays(tester), ['8']);

      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.pageUp);
      expectMonthFocus('8', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.escape);
      expect(focusLabel(), 'calendar');
      expect(tester.widget<Text>(periodTitle).data, startsWith('Prosinec'));
      expect(markedMonthDays(tester), ['8']);
      expect(inSidebar(find.text('Prosinec 2026')), findsOneWidget);
    }, variant: linux);

    testWidgets('Enter in the week shows the half hour it creates at', (
      tester,
    ) async {
      await paintFeedback(tester, editing: canEdit, sample: snapshot);
      await selectView(tester, LogicalKeyboardKey.digit2);
      final quickAdd = find.byType(QuickAdd);
      Future<void> expectSlot(DateTime start) async {
        expect(focusLabel(), 'calendar');
        final week = tester.widget<WeekView>(find.byType(WeekView));
        expect(week.selection?.$1, start);
        await _press(tester, LogicalKeyboardKey.enter);
        expect(tester.widget<QuickAdd>(quickAdd).draft.times.start, start);
        await _press(tester, LogicalKeyboardKey.escape);
        expect(quickAdd, findsNothing);
      }

      await _press(tester, LogicalKeyboardKey.arrowDown);
      await _press(tester, LogicalKeyboardKey.f9);
      expectMonthFocus('30', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.enter);
      await expectSlot(DateTime.utc(2026, 11, 30, 15));

      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      await _press(tester, LogicalKeyboardKey.enter);
      await expectSlot(DateTime.utc(2026, 12, 1, 9));
    }, variant: linux);

    testWidgets('Enter leaves the event cursor and the range behind', (
      tester,
    ) async {
      await paintFeedback(tester, editing: canEdit, sample: snapshot);
      await _press(tester, LogicalKeyboardKey.tab);
      expect(focusedEvent(), 'Tankování');
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(focusLabel(), 'calendar');

      await shiftPress(tester, LogicalKeyboardKey.arrowLeft);
      await shiftPress(tester, LogicalKeyboardKey.arrowLeft);
      expect(markedMonthDays(tester), unorderedEquals(['28', '29', '30']));
      await _press(tester, LogicalKeyboardKey.f9);
      expectMonthFocus('28', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.enter);
      expect(markedMonthDays(tester), ['28']);
    }, variant: linux);

    testWidgets('the cursor stays in view in a short panel', (tester) async {
      await paintFeedback(
        tester,
        sample: snapshot,
        size: const Size(640, 480),
        statusDetail:
            'The server is unreachable or did not respond. '
            'Check your connection and try again.',
      );
      void expectInView(String day, String month) {
        expectMonthFocus(day, month);
        final panel = tester.getRect(sidebar);
        final ring = tester.getRect(sidebarRing);
        expect(ring.top, greaterThanOrEqualTo(panel.top));
        expect(ring.bottom, lessThanOrEqualTo(panel.bottom + 0.01));
      }

      await _press(tester, LogicalKeyboardKey.f9);
      expectInView('30', 'Listopad 2026');
      // A mouse wheel can scroll the cursor away while the month has focus.
      tester
          .state<ScrollableState>(inSidebar(find.byType(Scrollable)))
          .position
          .jumpTo(0);
      await tester.pump();
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      expectInView('29', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.pageUp);
      expectInView('29', 'Říjen 2026');
    }, variant: linux);

    testWidgets('widening the window keeps the browsed day', (tester) async {
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: snapshot,
        size: const Size(640, 750),
      );
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expectMonthFocus('1', 'Prosinec 2026');
      tester.view.physicalSize = const Size(1440, 750);
      await tester.pumpAndSettle();
      expectMonthFocus('1', 'Prosinec 2026');
      await _press(tester, LogicalKeyboardKey.arrowRight);
      expectMonthFocus('2', 'Prosinec 2026');
    }, variant: linux);

    testWidgets('the cursor waits while the window is inactive', (
      tester,
    ) async {
      await paintFeedback(tester, editing: canEdit, sample: snapshot);
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.pageDown);
      expectMonthFocus('30', 'Prosinec 2026');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(focusLabel(), isNot('mini month'));
      expect(sidebarRing, findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expectMonthFocus('30', 'Prosinec 2026');
      await _press(tester, LogicalKeyboardKey.escape);
      expect(sidebarRing, findsNothing);
      expect(inSidebar(find.text('Listopad 2026')), findsOneWidget);
    }, variant: linux);

    testWidgets('mouse chevrons and days keep working while the month has '
        'focus', (tester) async {
      await paintFeedback(tester, editing: canEdit, sample: snapshot);
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.pageDown);
      expectMonthFocus('30', 'Prosinec 2026');
      await tester.tap(
        inSidebar(find.byIcon(Icons.chevron_right)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expectMonthFocus('1', 'Leden 2027');
      expect(tester.widget<Text>(periodTitle).data, startsWith('Leden'));

      await tester.tap(
        inSidebar(find.text('15')),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(focusLabel(), 'calendar');
      expect(sidebarRing, findsNothing);
      expect(markedMonthDays(tester), ['15']);
    }, variant: linux);

    testWidgets('the focused row announces its read-only status and marker', (
      tester,
    ) async {
      await paintFeedback(tester, sample: snapshot);
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.tab);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      final row = tester
          .getSemantics(inSidebar(find.text(work.name)))
          .getSemanticsData();
      expect(row.flagsCollection.isFocused, ui.Tristate.isTrue);
      expect(row.label, contains('Read-only'));
      expect(row.tooltip, 'W · Work');
    }, variant: linux);

    testWidgets('Tab switches to the calendars, which remember their row', (
      tester,
    ) async {
      final prefs = ValueNotifier(const CalendarPreferences());
      addTearDown(prefs.dispose);
      final saved = <Map<String, String>>[];
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: snapshot,
        preferences: prefs,
        savePreferences: _storeIn(prefs, saved),
      );
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      final day = markedMonthDays(tester);
      expect(day, ['29']);

      await _press(tester, LogicalKeyboardKey.f9);
      expect(sidebar, findsOneWidget);
      expectMonthFocus('29', 'Listopad 2026');
      expect(saved, isEmpty);
      await _press(tester, LogicalKeyboardKey.tab);
      expectRowFocus(tester, personal);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expectRowFocus(tester, work);
      await shiftPress(tester, LogicalKeyboardKey.tab);
      expectMonthFocus('29', 'Listopad 2026');

      await _press(tester, LogicalKeyboardKey.f9);
      expect(sidebar, findsNothing);
      expect(focusLabel(), 'calendar');
      expect(markedMonthDays(tester), day);
      expect(saved, [
        {'sidebar': 'false'},
      ]);

      await _press(tester, LogicalKeyboardKey.f9);
      expect(sidebar, findsOneWidget);
      expectMonthFocus('29', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.tab);
      expectRowFocus(tester, work);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(sidebar, findsOneWidget);
      expect(focusLabel(), 'calendar');
      expect(markedMonthDays(tester), day);
      expect(saved, [
        {'sidebar': 'false'},
        {'sidebar': 'true'},
      ]);
    }, variant: linux);

    testWidgets('sidebar keys keep the event cursor and focus visible', (
      tester,
    ) async {
      final toggles = <(Uri, bool)>[];
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: snapshot,
        toggle: (href, visible) => toggles.add((href, visible)),
      );
      await _press(tester, LogicalKeyboardKey.tab);
      expect(focusedEvent(), 'Tankování');
      final day = markedMonthDays(tester);

      await _press(tester, LogicalKeyboardKey.f9);
      expectMonthFocus('30', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.tab);
      await _press(tester, LogicalKeyboardKey.arrowUp);
      expectRowFocus(tester, personal);
      await _press(tester, LogicalKeyboardKey.end);
      expectRowFocus(tester, family);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expectRowFocus(tester, family);
      await _press(tester, LogicalKeyboardKey.space);
      expectRowFocus(tester, family);
      await _press(tester, LogicalKeyboardKey.arrowUp);
      expectRowFocus(tester, work);
      await _press(tester, LogicalKeyboardKey.enter);
      expectRowFocus(tester, work);
      expect(toggles, [(family.href, true), (work.href, false)]);
      await _shot(tester, 'sidebar-focus');

      await _press(tester, LogicalKeyboardKey.home);
      expectRowFocus(tester, personal);
      for (final key in [
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.delete,
      ]) {
        await _press(tester, key);
        expectRowFocus(tester, personal);
      }
      expect(markedMonthDays(tester), day);
      expect(find.byType(EventDetails), findsNothing);
      expect(find.byType(EventEditor), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);

      await _press(tester, LogicalKeyboardKey.escape);
      expect(sidebar, findsOneWidget);
      expect(focusedEvent(), 'Tankování');
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.arrowRight);
      await _press(tester, LogicalKeyboardKey.delete);
      expectMonthFocus('1', 'Prosinec 2026');
      await _press(tester, LogicalKeyboardKey.escape);
      expect(focusedEvent(), 'Tankování');
      expect(markedMonthDays(tester), day);
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.f9);
      expect(sidebar, findsNothing);
      expect(focusedEvent(), 'Tankování');
      expect(markedMonthDays(tester), day);
    }, variant: linux);

    testWidgets(
      'narrow sidebar restores focus and keeps the docked preference',
      (tester) async {
        final prefs = ValueNotifier(const CalendarPreferences());
        addTearDown(prefs.dispose);
        final saved = <Map<String, String>>[];
        await paintFeedback(
          tester,
          editing: canEdit,
          sample: snapshot,
          size: const Size(640, 750),
          preferences: prefs,
          savePreferences: _storeIn(prefs, saved),
        );
        expect(sidebar, findsNothing);
        await _press(tester, LogicalKeyboardKey.tab);
        expect(focusedEvent(), 'Tankování');

        await _press(tester, LogicalKeyboardKey.f9);
        expectMonthFocus('30', 'Listopad 2026');
        await _press(tester, LogicalKeyboardKey.tab);
        expectRowFocus(tester, personal);
        await _press(tester, LogicalKeyboardKey.end);
        await _press(tester, LogicalKeyboardKey.escape);
        expect(sidebar, findsNothing);
        expect(focusedEvent(), 'Tankování');

        await tester.tap(toolbar, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(sidebar, findsOneWidget);
        expect(focusedEvent(), 'Tankování');
        await _press(tester, LogicalKeyboardKey.f9);
        await _press(tester, LogicalKeyboardKey.tab);
        expectRowFocus(tester, family);
        await _press(tester, LogicalKeyboardKey.f9);
        expect(sidebar, findsNothing);
        expect(focusedEvent(), 'Tankování');

        await _press(tester, LogicalKeyboardKey.f9);
        await _press(tester, LogicalKeyboardKey.arrowLeft);
        await _press(tester, LogicalKeyboardKey.enter);
        expect(sidebar, findsNothing);
        expect(focusLabel(), 'calendar');
        expect(markedMonthDays(tester), ['29']);
        expect(saved, isEmpty);
      },
      variant: linux,
    );

    testWidgets('global shortcuts work from the sidebar', (tester) async {
      var synchronizations = 0;
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: snapshot,
        sync: () => synchronizations++,
      );
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.f5);
      await control(tester, LogicalKeyboardKey.keyR);
      expect(synchronizations, 2);
      await selectView(tester, LogicalKeyboardKey.digit2);
      expect(find.byType(WeekView), findsOneWidget);
      expectMonthFocus('30', 'Listopad 2026');
      await _press(
        tester,
        LogicalKeyboardKey.arrowRight,
        modifier: LogicalKeyboardKey.altLeft,
      );
      expectMonthFocus('7', 'Prosinec 2026');

      await _press(tester, LogicalKeyboardKey.tab);
      expectRowFocus(tester, personal);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await shiftPress(tester, LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(find.text('Go to the sidebar / hide it'), findsOneWidget);
      expect(
        find.text(
          'In the sidebar month: choose a day, previous or next month, today, '
          'go to the chosen day',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'In the sidebar: switch between the month and the calendars, move, '
          'show or hide a calendar, back to the calendar',
        ),
        findsOneWidget,
      );
      await _press(tester, LogicalKeyboardKey.escape);
      expectRowFocus(tester, personal);
      await _press(tester, LogicalKeyboardKey.f10);
      expect(find.text('Keyboard shortcuts'), findsOneWidget);
    }, variant: linux);

    testWidgets('mouse clicks still toggle rows and the toolbar', (
      tester,
    ) async {
      final toggles = <(Uri, bool)>[];
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: snapshot,
        toggle: (href, visible) => toggles.add((href, visible)),
      );
      final workRow = find.byKey(ValueKey(work.href));
      await tester.tap(workRow, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(toggles, [(work.href, false)]);
      expect(focusLabel(), 'calendar');
      await _press(tester, LogicalKeyboardKey.arrowLeft);
      expect(markedMonthDays(tester), ['29']);

      await tester.tap(toolbar, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(sidebar, findsNothing);
      await tester.tap(toolbar, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(sidebar, findsOneWidget);
      expect(focusLabel(), 'calendar');
    }, variant: linux);

    testWidgets('F9 also works with no available calendars', (tester) async {
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: CalendarSnapshot([unavailable], []),
      );
      await _press(tester, LogicalKeyboardKey.f9);
      expect(sidebar, findsOneWidget);
      expectMonthFocus('30', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.tab);
      expectMonthFocus('30', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.f9);
      expect(sidebar, findsNothing);
      expect(focusLabel(), 'calendar');
    }, variant: linux);

    testWidgets('Tab reveals the remembered row and Shift+Tab the month', (
      tester,
    ) async {
      final many = CalendarSnapshot([
        for (var i = 0; i < 24; i++)
          CalendarInfo(href: _local.resolve('many-$i/'), name: 'Calendar $i'),
      ], sample.resources);
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: many,
        size: const Size(1440, 620),
      );
      final last = many.calendars.last;
      await _press(tester, LogicalKeyboardKey.f9);
      await _press(tester, LogicalKeyboardKey.tab);
      await _press(tester, LogicalKeyboardKey.end);
      await _press(tester, LogicalKeyboardKey.f9);
      expect(sidebar, findsNothing);
      await _press(tester, LogicalKeyboardKey.f9);
      expectMonthFocus('30', 'Listopad 2026');
      await _press(tester, LogicalKeyboardKey.tab);
      expectRowFocus(tester, last);
      final panel = tester.getRect(sidebar);
      final row = tester.getRect(find.byKey(ValueKey(last.href)));
      expect(row.top, greaterThanOrEqualTo(panel.top));
      expect(row.bottom, lessThanOrEqualTo(panel.bottom + 0.01));

      await shiftPress(tester, LogicalKeyboardKey.tab);
      expectMonthFocus('30', 'Listopad 2026');
      final title = tester.getRect(inSidebar(find.text('Listopad 2026')));
      expect(title.top, greaterThanOrEqualTo(panel.top));
    }, variant: linux);

    testWidgets('a month chevron keeps Enter and Tab goes on to the month', (
      tester,
    ) async {
      await paintFeedback(tester, editing: canEdit, sample: snapshot);
      final previous = inSidebar(find.byIcon(Icons.chevron_left));
      Focus.of(tester.element(previous)).requestFocus();
      await tester.pump();
      final chevron = FocusManager.instance.primaryFocus;
      await _press(tester, LogicalKeyboardKey.enter);
      expect(inSidebar(find.text('Říjen 2026')), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, chevron);
      await _press(tester, LogicalKeyboardKey.tab);
      expectMonthFocus('1', 'Říjen 2026');
    }, variant: linux);
  });

  testWidgets('Tab walks the month events and Enter opens them for editing', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    final details = find.byType(EventDetails);

    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Tankování');
    expect(markedMonthDays(tester), ['30']);
    await _shot(tester, 'keyboard-month-event');
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Kombucha');
    expect(markedMonthDays(tester), ['6']);
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Skulkyho narozeniny');
    await shiftPress(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Kombucha');
    expect(markedMonthDays(tester), ['6']);

    await _press(tester, LogicalKeyboardKey.enter);
    expect(tester.widget<EventDetails>(details).event.title, 'Kombucha');
    expect(tester.widget<EventDetails>(details).keyboard, isTrue);
    expect(buttonFocused('Edit event'), isTrue);
    await _shot(tester, 'keyboard-month-details');
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(EventEditor), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(EventEditor), findsNothing);
    expect(focusedEvent(), 'Kombucha');

    await _press(tester, LogicalKeyboardKey.escape);
    expect(focusedEvent(), isNull);
    expect(focusLabel(), 'calendar');
    expect(markedMonthDays(tester), ['6']);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(markedMonthDays(tester), ['7']);
    await shiftPress(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Kombucha');
    expect(markedMonthDays(tester), ['6']);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel(), 'calendar');
    expect(markedMonthDays(tester), ['13']);

    await tester.tap(chip('Tankování'));
    await tester.pumpAndSettle();
    expect(tester.widget<EventDetails>(details).keyboard, isFalse);
    expect(buttonFocused('Edit event'), isFalse);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(details, findsNothing);
    await tester.tap(chip('Tankování'));
    await tester.pumpAndSettle();
    await _press(tester, LogicalKeyboardKey.enter);
    expect(details, findsNothing);
    expect(find.byType(EventEditor), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
  });

  testWidgets('Shift and the arrows select month days for a new event', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    final quickAdd = find.byType(QuickAdd);
    await shiftPress(tester, LogicalKeyboardKey.arrowLeft);
    await shiftPress(tester, LogicalKeyboardKey.arrowLeft);
    expect(markedMonthDays(tester), unorderedEquals(['28', '29', '30']));
    await _shot(tester, 'keyboard-month-range');
    await _press(tester, LogicalKeyboardKey.enter);
    final times = tester.widget<QuickAdd>(quickAdd).draft.times;
    expect(times.allDay, isTrue);
    expect(times.start, DateTime.utc(2026, 11, 28));
    expect(times.end, DateTime.utc(2026, 12, 1));
    await _press(tester, LogicalKeyboardKey.escape);
    expect(quickAdd, findsNothing);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(markedMonthDays(tester), ['28']);
    await shiftPress(tester, LogicalKeyboardKey.arrowUp);
    expect(markedMonthDays(tester), hasLength(8));
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(markedMonthDays(tester), ['28']);
  });

  testWidgets('Tab never stops on grid days or mini calendar days', (
    tester,
  ) async {
    await paintFeedback(
      tester,
      sample: CalendarSnapshot(_monthFeedback().calendars, const []),
    );
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusLabel(), isNot('calendar'));
    await _shot(tester, 'keyboard-header-focus');
    final visited = <Element>[];
    for (var i = 0; i < 40; i++) {
      final context = FocusManager.instance.primaryFocus!.context! as Element;
      expect(
        context.findAncestorWidgetOfExactType<ExcludeFocusTraversal>(),
        isNull,
      );
      expect(
        find.ancestor(
          of: find.byElementPredicate((element) => element == context),
          matching: find.byType(MonthView),
        ),
        findsNothing,
      );
      visited.add(context);
      await _press(tester, LogicalKeyboardKey.tab);
    }
    expect(visited.toSet().length, lessThan(25));
  });

  testWidgets('Delete stages the focused event and Ctrl+Z restores it', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    await control(tester, LogicalKeyboardKey.keyG);
    await tester.enterText(find.byType(TextField), '2026-11-12');
    await submit(tester);
    expect(markedMonthDays(tester), ['12']);
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Skulkyho narozeniny');

    await _press(tester, LogicalKeyboardKey.delete);
    expect(find.text('Event deleted'), findsOneWidget);
    expect(find.text('Ctrl+Z'), findsOneWidget);
    expect(chip('Skulkyho narozeniny'), findsNothing);
    expect(focusLabel(), 'calendar');
    await control(tester, LogicalKeyboardKey.keyZ);
    expect(find.text('Event deleted'), findsNothing);
    expect(chip('Skulkyho narozeniny'), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.tab);
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Kombucha');
    await _press(tester, LogicalKeyboardKey.delete);
    expect(find.text('Delete multiple events?'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.text('Delete multiple events?'), findsNothing);
    expect(find.text('Event deleted'), findsNothing);
    expect(focusedEvent(), 'Kombucha');

    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(EventDetails), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.delete);
    expect(find.byType(EventDetails), findsNothing);
    await tester.tap(find.text('Only this event'));
    await tester.pumpAndSettle();
    expect(find.text('Event deleted'), findsOneWidget);
    await control(tester, LogicalKeyboardKey.keyZ);
    expect(find.text('Event deleted'), findsNothing);
  });

  testWidgets(
    'deleting one occurrence stored without its series says why it fails',
    (tester) async {
      final calendar = CalendarInfo(
        href: _local.resolve('personal/'),
        name: 'Kalendář',
        readOnly: false,
      );
      await paintFeedback(
        tester,
        editing: canEdit,
        sample: CalendarSnapshot(
          [calendar],
          [
            CalendarResource(
              calendar: calendar.href,
              href: calendar.href.resolve('team-sync.ics'),
              etag: '"1"',
              raw: vcalendar(
                vevent('team-sync', [
                  'SUMMARY:Team sync',
                  'RECURRENCE-ID:20261112T090000Z',
                  'DTSTART:20261112T130000Z',
                  'DTEND:20261112T140000Z',
                ]),
              ),
            ),
          ],
        ),
      );
      await _press(tester, LogicalKeyboardKey.tab);
      expect(focusedEvent(), 'Team sync');
      await _press(tester, LogicalKeyboardKey.delete);
      expect(buttonFocused('Only this event'), isTrue);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(find.text('Delete multiple events?'), findsNothing);
      expect(find.text('Event deleted'), findsNothing);
      expect(
        find.text(
          'EasyCalendar cannot safely apply this change to this event.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('week hours follow a 12-hour time format', (tester) async {
    await _size(tester, const Size(1440, 900));
    await _paint(
      tester,
      screen(sample: _monthFeedback(), now: DateTime.utc(2026, 11, 30, 13, 30)),
      locale: const Locale('en'),
      desktop: const DesktopAppearance(
        family: _fontName,
        points: 18,
        timeLocale: 'en_US.UTF-8',
        firstWeekday: DateTime.sunday,
      ),
    );
    await selectView(tester, LogicalKeyboardKey.digit2);
    expect(hourTick('3:00\u202fPM'), findsOneWidget);
    expect(hourTick('15:00'), findsNothing);
  });

  testWidgets('a step to the next or previous period paints its events at once', (
    tester,
  ) async {
    final calendar = CalendarInfo(
      href: _local.resolve('personal/'),
      name: 'Kalendář',
      readOnly: false,
    );
    String date(DateTime day) =>
        '${day.year}${'${day.month}'.padLeft(2, '0')}${'${day.day}'.padLeft(2, '0')}';
    final sample = CalendarSnapshot(
      [calendar],
      [
        for (var day = 0; day < 90; day++)
          CalendarResource(
            calendar: calendar.href,
            href: calendar.href.resolve('day-$day.ics'),
            etag: '"1"',
            raw: vcalendar(
              vevent('day-$day', [
                'SUMMARY:Day $day',
                'DTSTART;VALUE=DATE:${date(shiftDays(DateTime.utc(2026, 10, 1), day))}',
              ]),
            ),
          ),
      ],
    );
    await _size(tester, const Size(1440, 900));
    await _paint(
      tester,
      screen(sample: sample, now: DateTime.utc(2026, 11, 15, 9)),
      locale: const Locale('en'),
      desktop: feedbackDesktop,
    );
    for (
      var wait = 0;
      wait < 200 && chip('Day 45').evaluate().isEmpty;
      wait++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(chip('Day 45'), findsOneWidget);
    // The worker answers in order, so this query returns after the prefetched ones.
    final index = tester
        .widget<CalendarScreen>(find.byType(CalendarScreen))
        .index;
    await tester.runAsync(
      () => index.windowInWorker(
        DateTime.utc(2026, 11, 1),
        DateTime.utc(2026, 11, 2),
      ),
    );
    await tester.pump();

    // Without the worker's help, so only a prepared window can show them.
    await _press(tester, LogicalKeyboardKey.pageDown);
    expect(chip('Day 76'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.pageUp);
    await _press(tester, LogicalKeyboardKey.pageUp);
    expect(chip('Day 15'), findsOneWidget);
  });

  testWidgets('Tab reaches hidden month events through +N', (tester) async {
    final prefs = ValueNotifier(const CalendarPreferences({'monthZoom': '1'}));
    addTearDown(prefs.dispose);
    await paintFeedback(
      tester,
      size: const Size(1000, 620),
      preferences: prefs,
      sample: _phase6bSample(crowdedToday: true),
    );
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Tankování');
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedOn(find.text('+2')), isTrue);
    await _shot(tester, 'keyboard-month-more');
    await _press(tester, LogicalKeyboardKey.enter);
    expect(focusedEvent(), 'Tankování');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final hidden = focusedEvent();
    expect(hidden, isIn(['Porada', 'Oběd']));
    await _press(tester, LogicalKeyboardKey.enter);
    final details = tester.widget<EventDetails>(find.byType(EventDetails).last);
    expect(details.event.title, hidden);
    expect(details.keyboard, isTrue);
  });

  testWidgets('week arrows pick half hours, Shift extends them and Tab walks', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    await selectView(tester, LogicalKeyboardKey.digit2);
    final quickAdd = find.byType(QuickAdd);
    Future<(DateTime, DateTime)> create() async {
      await _press(tester, LogicalKeyboardKey.enter);
      expect(quickAdd, findsOneWidget);
      final times = tester.widget<QuickAdd>(quickAdd).draft.times;
      expect(times.allDay, isFalse);
      return (times.start, times.end);
    }

    Future<void> dismiss() async {
      await _press(tester, LogicalKeyboardKey.escape);
      expect(quickAdd, findsNothing);
    }

    await _press(tester, LogicalKeyboardKey.arrowDown);
    await shiftPress(tester, LogicalKeyboardKey.arrowDown);
    await shiftPress(tester, LogicalKeyboardKey.arrowDown);
    final selection = find.descendant(
      of: find.byType(WeekView),
      matching: find.byWidgetPredicate(
        (widget) => widget is ColoredBox && widget.color == rule,
      ),
    );
    expect(selection, findsOneWidget);
    expect(
      tester.getRect(selection).top,
      closeTo(tester.getTopLeft(hourTick('15:00')).dy, 2),
    );
    expect(
      tester.getRect(selection).height,
      closeTo(
        1.5 *
            (tester.getTopLeft(hourTick('16:00')).dy -
                tester.getTopLeft(hourTick('15:00')).dy),
        2,
      ),
    );
    await _shot(tester, 'keyboard-week-selection');
    expect(await create(), (
      DateTime.utc(2026, 11, 30, 15),
      DateTime.utc(2026, 11, 30, 16, 30),
    ));
    await dismiss();

    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(await create(), (
      DateTime.utc(2026, 12, 1, 16),
      DateTime.utc(2026, 12, 1, 16, 30),
    ));
    await dismiss();
    await _press(tester, LogicalKeyboardKey.escape);

    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Kombucha');
    expect(selection, findsNothing);
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Tankování');
    await _press(tester, LogicalKeyboardKey.escape);
    expect(focusLabel(), 'calendar');
    expect(await create(), (
      DateTime.utc(2026, 11, 30, 13, 30),
      DateTime.utc(2026, 11, 30, 14),
    ));
    await dismiss();
  });

  testWidgets('the agenda announces its selected date on the date button', (
    tester,
  ) async {
    await _size(tester);
    await _paint(tester, screen(), locale: const Locale('en'));
    await selectView(tester, LogicalKeyboardKey.digit3);
    final date = tester.semantics
        .simulatedAccessibilityTraversal()
        .map((node) => node.getSemanticsData())
        .singleWhere((data) => data.tooltip == 'Wednesday, September 16');
    expect(date.flagsCollection.isButton, isTrue);
    expect(date.flagsCollection.isSelected, ui.Tristate.isTrue);
  }, variant: linux);

  testWidgets('agenda arrows move through events and Enter opens one', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    await selectView(tester, LogicalKeyboardKey.digit3);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedEvent(), 'Tankování');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedEvent(), 'Kombucha');
    await _press(tester, LogicalKeyboardKey.tab);
    expect(focusedEvent(), 'Prosincová schůzka');
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusedEvent(), 'Kombucha');
    await _shot(tester, 'keyboard-agenda-event');
    await _press(tester, LogicalKeyboardKey.enter);
    final details = tester.widget<EventDetails>(find.byType(EventDetails));
    expect(details.event.title, 'Kombucha');
    expect(details.keyboard, isTrue);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(focusedEvent(), 'Kombucha');
    await _press(tester, LogicalKeyboardKey.escape);
    expect(focusLabel(), 'calendar');
  });

  testWidgets('search arrows choose a result and Enter opens its details', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    await control(tester, LogicalKeyboardKey.keyF);
    await tester.enterText(find.byType(TextField), 'ov');
    await tester.pumpAndSettle();
    final panel = find.byKey(const Key('calendar-search-panel'));
    final rows = find.descendant(of: panel, matching: find.byType(TextButton));
    expect(rows, findsNWidgets(3));
    String title(int i) => tester
        .widget<Text>(
          find.descendant(
            of: rows.at(i),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Text &&
                  widget.style?.fontWeight == FontWeight.w800 &&
                  widget.style?.height == null,
            ),
          ),
        )
        .data!;
    bool active(int i) => tester
        .widget<FocusOutline>(
          find.ancestor(of: rows.at(i), matching: find.byType(FocusOutline)),
        )
        .enabled;
    expect([for (var i = 0; i < 3; i++) active(i)], [true, false, false]);
    expect(find.text('↑ ↓ choose a result, Enter opens it'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect([for (var i = 0; i < 3; i++) active(i)], [false, true, false]);
    await _shot(tester, 'keyboard-search');
    final chosen = title(1);
    await submit(tester);
    expect(panel, findsNothing);
    final details = tester.widget<EventDetails>(find.byType(EventDetails));
    expect(details.event.title, chosen);
    expect(details.keyboard, isTrue);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(EventDetails), findsNothing);
    expect(focusedEvent(), chosen);
  });

  testWidgets('Ctrl+G jumps to a typed date and rejects an invalid one', (
    tester,
  ) async {
    await paintFeedback(tester);
    await control(tester, LogicalKeyboardKey.keyG);
    final field = find.byType(TextField);
    await tester.enterText(field, '31. 2. 2027');
    await submit(tester);
    expect(find.text('Enter a valid date'), findsOneWidget);
    await tester.enterText(field, '14. 3. 2027');
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid date'), findsNothing);
    await submit(tester);
    expect(field, findsNothing);
    expect(tester.widget<Text>(periodTitle).data, startsWith('Březen'));
    expect(markedMonthDays(tester), ['14']);
    expect(focusLabel(), 'calendar');
    await control(tester, LogicalKeyboardKey.keyG);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(field, findsNothing);
  });

  testWidgets('menus and tooltips teach the keys without large headings', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    expect(tester.widget<Text>(periodTitle).style?.fontSize, 20);
    for (final hint in [
      'Toggle sidebar (F9)',
      'New event (Ctrl+N)',
      'Today (Home)',
      'Previous period (Page Up)',
      'Next period (Page Down)',
      'Month (Alt+1)',
      'Week (Alt+2)',
      'Agenda (Alt+3)',
      'Synced (F5)',
      'Search events (Ctrl+F)',
      'Main menu (F10)',
    ]) {
      expect(find.byTooltip(hint), findsOneWidget, reason: hint);
    }

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Today')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Today (Home)'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Today (Home)'), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();

    await _press(tester, LogicalKeyboardKey.f10);
    for (final key in ['F5', 'Ctrl+G', 'Ctrl+,', 'Ctrl+?']) {
      expect(find.text(key), findsOneWidget, reason: key);
    }
    await _shot(tester, 'keyboard-menu');
    await tester.tap(find.text('Go to date'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Go to date'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);

    await tester.tap(chip('Tankování'));
    await tester.pumpAndSettle();
    final title = tester.widget<Text>(
      find.descendant(
        of: find.byType(EventDetails),
        matching: find.text('Tankování'),
      ),
    );
    expect(title.style?.fontSize, 19);
    expect(find.byTooltip('Close (Esc)'), findsOneWidget);
    expect(find.byTooltip('Enter'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
  });

  CalendarSnapshot birthdaySample(List<String> extra) {
    final calendar = CalendarInfo(
      href: _local.resolve('personal/'),
      name: 'Kalendář',
      readOnly: false,
    );
    return CalendarSnapshot(
      [calendar],
      [
        CalendarResource(
          calendar: calendar.href,
          href: calendar.href.resolve('skulky.ics'),
          etag: '"1"',
          raw: vcalendar(
            vevent('skulky', [
              'SUMMARY:Skulkyho narozeniny',
              'DTSTART;VALUE=DATE:20241203',
              'DTEND;VALUE=DATE:20241204',
              'RRULE:FREQ=YEARLY',
              ...extra,
            ]),
          ),
        ),
      ],
    );
  }

  testWidgets('a birthday shows the age it celebrates each year', (
    tester,
  ) async {
    await paintFeedback(
      tester,
      editing: canEdit,
      sample: birthdaySample([
        'CATEGORIES:Birthday',
        'X-EASYCALENDAR-BIRTH-YEAR:2018',
      ]),
    );
    expect(tester.widget<EventChip>(chip('Skulkyho narozeniny')).event.age, 8);
    expect(find.textContaining('(8)'), findsWidgets);
    await tester.tap(chip('Skulkyho narozeniny'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(EventDetails),
        matching: find.text('Skulkyho narozeniny (8)'),
      ),
      findsOneWidget,
    );
    expect(find.text('Birthday, born in 2018'), findsOneWidget);
    await _shot(tester, 'birthday-details');
    await _press(tester, LogicalKeyboardKey.escape);

    await selectView(tester, LogicalKeyboardKey.digit3);
    expect(
      find.descendant(
        of: find.byType(EventRow),
        matching: find.text('Skulkyho narozeniny (8)'),
      ),
      findsOneWidget,
    );
    await selectView(tester, LogicalKeyboardKey.digit1);
    await control(tester, LogicalKeyboardKey.keyG);
    await tester.enterText(find.byType(TextField), '2027-12-03');
    await submit(tester);
    expect(tester.widget<EventChip>(chip('Skulkyho narozeniny')).event.age, 9);
  });

  testWidgets('the editor turns a yearly event into a birthday with an age', (
    tester,
  ) async {
    final updates = <(EventPatch, EditScope)>[];
    await paintFeedback(
      tester,
      editing: CalendarEditing(
        create: (_) async {},
        update: (_, patch, scope, _) async => updates.add((patch!, scope)),
        saveDefaults: (_, _) async {},
      ),
      sample: birthdaySample(const [
        'BEGIN:VALARM',
        'ACTION:DISPLAY',
        'DESCRIPTION:Skulky',
        'TRIGGER:PT9H',
        'END:VALARM',
      ]),
    );
    expect(find.textContaining('(8)'), findsNothing);
    await tester.tap(chip('Skulkyho narozeniny'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Edit event');
    expect(find.text('Age in 2026'), findsNothing);
    expect(find.text('On the day at 09:00'), findsOneWidget);
    await tester.tap(find.byTooltip('Type'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Birthday');
    final age = find.widgetWithText(TextField, 'Age in 2026');
    expect(age, findsOneWidget);
    await tester.enterText(age, '2030');
    await tester.pumpAndSettle();
    expect(
      find.text('Enter an age or a year of birth that is not in the future.'),
      findsOneWidget,
    );
    await tester.enterText(age, '8');
    await tester.pumpAndSettle();
    expect(find.text('Born in 2018'), findsOneWidget);
    await _shot(tester, 'birthday-editor');
    await tapText(tester, 'Done');
    expect(find.text('Modify multiple events?'), findsNothing);
    final (patch, scope) = updates.single;
    expect(scope, EditScope.all);
    expect(patch.after.kind, EventKind.birthday);
    expect(patch.after.birthYear, 2018);
    expect(patch.ruleChanged, isFalse);
    expect(patch.names, {'CATEGORIES', birthYearProperty});
  });

  testWidgets('a new birthday is all day and repeats every year', (
    tester,
  ) async {
    final created = <EventDraft>[];
    await paintFeedback(
      tester,
      editing: CalendarEditing(
        create: (draft) async => created.add(draft),
        update: (_, _, _, _) async {},
        saveDefaults: (_, _) async {},
      ),
    );
    await control(tester, LogicalKeyboardKey.keyN);
    await tester.enterText(find.byType(TextField), 'Jirkovy narozeniny');
    await tapText(tester, 'Edit Details');
    await tester.tap(find.byTooltip('Type'));
    await tester.pumpAndSettle();
    await tapText(tester, 'Birthday');
    await tester.enterText(
      find.widgetWithText(TextField, 'Age in 2026'),
      '1986',
    );
    await tester.pumpAndSettle();
    expect(find.text('Born in 1986'), findsOneWidget);
    await _press(
      tester,
      LogicalKeyboardKey.enter,
      modifier: LogicalKeyboardKey.controlLeft,
    );
    final draft = created.single;
    expect(draft.kind, EventKind.birthday);
    expect(draft.birthYear, 1986);
    expect(draft.times.allDay, isTrue);
    expect(draft.times.end, shiftDays(draft.times.start, 1));
    expect(draft.rule, 'FREQ=YEARLY');
  });

  for (final points in [12.0, 18.0]) {
    testWidgets('medication keyboard form and summary at $points pt', (
      tester,
    ) async {
      final saved = <MedicationChange>[];
      final editing = CalendarEditing(
        create: (_) async => fail('A plan must use the medication writer'),
        update: (_, _, _, _) async {},
        saveDefaults: (_, _) async {},
        saveMedication: (change) async => saved.add(change),
      );
      final suffix = points.toInt();
      await _size(tester, const Size(1440, 1020));
      await _paint(
        tester,
        screen(
          editing: editing,
          now: medicationNow,
          sample: CalendarSnapshot([medicationCalendar], []),
        ),
        desktop: DesktopAppearance(
          family: _fontName,
          points: points,
          timeLocale: 'cs_CZ.UTF-8',
          firstWeekday: DateTime.monday,
        ),
      );
      await control(tester, LogicalKeyboardKey.keyN);
      expect(find.byType(QuickAdd), findsOneWidget);
      final details = find.text('Upravit podrobnosti');
      for (
        var i = 0;
        i < 4 && !Focus.of(tester.element(details)).hasFocus;
        i++
      ) {
        await _press(tester, LogicalKeyboardKey.tab);
      }
      expect(Focus.of(tester.element(details)).hasFocus, isTrue);
      await _press(tester, LogicalKeyboardKey.enter);
      await _press(
        tester,
        LogicalKeyboardKey.keyT,
        modifier: LogicalKeyboardKey.altLeft,
      );
      final medicationItem = find.text('Lék');
      expect(medicationItem, findsOneWidget);
      await _press(tester, LogicalKeyboardKey.tab);
      for (
        var i = 0;
        i < 5 && !Focus.of(tester.element(medicationItem)).hasFocus;
        i++
      ) {
        await _press(tester, LogicalKeyboardKey.tab);
      }
      expect(Focus.of(tester.element(medicationItem)).hasFocus, isTrue);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(find.byType(MedicationForm), findsOneWidget);
      expect(find.text('Nový plán léku'), findsOneWidget);

      Finder field(String label) => find.widgetWithText(TextField, label);
      bool focused(Finder finder) => tester
          .widget<EditableText>(
            find.descendant(of: finder, matching: find.byType(EditableText)),
          )
          .focusNode
          .hasFocus;
      Future<void> put(Finder finder, String value) async {
        await tester.ensureVisible(finder);
        await tester.enterText(finder, value);
        await tester.pumpAndSettle();
      }

      final name = field('Název léku');
      expect(focused(name), isTrue);
      await put(name, 'Isoprinosin');
      await _press(tester, LogicalKeyboardKey.tab);
      expect(Focus.of(tester.element(find.text('tbl'))).hasFocus, isTrue);
      await _press(tester, LogicalKeyboardKey.tab);
      final person = field('Pro koho (nepovinné)');
      expect(focused(person), isTrue);
      await put(person, 'Anička');
      await _press(tester, LogicalKeyboardKey.tab);
      final doctor = field('Jméno lékaře (nepovinné)');
      expect(focused(doctor), isTrue);
      await put(doctor, 'MUDr. Nováková');
      await _press(tester, LogicalKeyboardKey.tab);
      final phone = field('Telefon lékaře (nepovinné)');
      expect(focused(phone), isTrue);
      await put(phone, '603 123 456');
      Scrollable.of(tester.element(find.byTooltip('Typ (Alt+T)'))).position
          .jumpTo(0);
      await tester.pumpAndSettle();
      await _shot(tester, 'medication-form-$suffix');

      final units = field('Jednotek na dávku');
      await put(units, '2');
      await _press(
        tester,
        LogicalKeyboardKey.keyA,
        modifier: LogicalKeyboardKey.altLeft,
      );
      final quantities = field('Jednotek v balení');
      expect(quantities, findsNWidgets(2));
      expect(focused(quantities.last), isTrue);
      expect(tester.widget<TextField>(units.last).controller!.text, '2');
      await _press(
        tester,
        LogicalKeyboardKey.tab,
        modifier: LogicalKeyboardKey.shiftLeft,
      );
      final continuation = find.text('Pokračovat ze stejného balení');
      expect(Focus.of(tester.element(continuation)).hasFocus, isTrue);
      await _press(
        tester,
        LogicalKeyboardKey.tab,
        modifier: LogicalKeyboardKey.shiftLeft,
      );
      final remove = find.byTooltip('Odebrat balení 2 (Enter)');
      expect(Focus.of(tester.element(remove)).hasFocus, isTrue);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(quantities, findsOneWidget);
      await _press(
        tester,
        LogicalKeyboardKey.keyA,
        modifier: LogicalKeyboardKey.altLeft,
      );
      await put(units.last, '1');
      await _press(
        tester,
        LogicalKeyboardKey.tab,
        modifier: LogicalKeyboardKey.shiftLeft,
      );
      await _press(
        tester,
        LogicalKeyboardKey.tab,
        modifier: LogicalKeyboardKey.shiftLeft,
      );
      expect(Focus.of(tester.element(continuation)).hasFocus, isTrue);
      await _press(tester, LogicalKeyboardKey.space);
      final toggle = find.widgetWithText(
        CalendarToggleTile,
        'Pokračovat ze stejného balení',
      );
      expect(tester.widget<CalendarToggleTile>(toggle).value, isTrue);
      expect(
        find.descendant(of: toggle, matching: find.byType(FocusOutline)),
        findsOneWidget,
      );
      final doseChangeHeading = find.text('Změna dávkování v balení 1');
      expect(doseChangeHeading, findsOneWidget);
      expect(field('Jednotek z tohoto balení'), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(doseChangeHeading),
        alignment: 0.1,
      );
      await tester.pumpAndSettle();
      await _shot(tester, 'medication-dose-change-focus-$suffix');
      final doseAlarm = find.widgetWithText(
        CalendarToggleTile,
        'Připomenout v čase dávky',
      );
      final evening = find.widgetWithText(
        CalendarToggleTile,
        'Připomenout večer před první dávkou dne',
      );
      await tester.ensureVisible(doseAlarm);
      Focus.of(
        tester.element(
          find.descendant(of: doseAlarm, matching: find.byType(Text)),
        ),
      ).requestFocus();
      await tester.pumpAndSettle();
      await _press(tester, LogicalKeyboardKey.tab);
      expect(
        Focus.of(
          tester.element(find.text('Připomenout večer před první dávkou dne')),
        ).hasFocus,
        isTrue,
      );
      expect(tester.widget<CalendarToggleTile>(evening).value, isFalse);
      await _press(tester, LogicalKeyboardKey.space);
      expect(tester.widget<CalendarToggleTile>(evening).value, isTrue);
      final eveningTime = field('Čas večerní připomínky');
      expect(tester.widget<TextField>(eveningTime).controller!.text, '21:30');
      await _shot(tester, 'medication-evening-focus-$suffix');
      await _press(tester, LogicalKeyboardKey.tab);
      expect(focused(eveningTime), isTrue);
      await put(eveningTime, '25:30');
      expect(
        find.text('Zadejte platný čas večerní připomínky.'),
        findsOneWidget,
      );
      await put(eveningTime, '20:45');
      await _press(
        tester,
        LogicalKeyboardKey.keyS,
        modifier: LogicalKeyboardKey.altLeft,
      );
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'Medication summary',
      );
      expect(
        find.textContaining('Připomínka večer předem v 20:45'),
        findsOneWidget,
      );
      expect(find.textContaining('25 dávek • 2 tbl na dávku'), findsOneWidget);
      expect(
        find.textContaining('Změna dávkování v balení 1 •'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Zavolat o další balení: Isoprinosin (Anička), MUDr. Nováková, 603 123 456',
        ),
        findsOneWidget,
      );
      await _shot(tester, 'medication-summary-$suffix');
      await control(tester, LogicalKeyboardKey.keyS);
      expect(saved.single.state.plan.packs.map((pack) => pack.perDose), [2, 1]);
      expect(saved.single.state.plan.packNumbers, [0, 0]);
      expect(saved.single.state.plan.person, 'Anička');
      expect(saved.single.state.plan.doctor, 'MUDr. Nováková');
      expect(saved.single.state.plan.phone, '603 123 456');
      expect(saved.single.state.call, DateTime.utc(2026, 12, 17, 8));
      expect(find.byType(MedicationForm), findsNothing);
    });

    testWidgets('reopens and ends a medication plan at $points pt', (
      tester,
    ) async {
      final original = medicationChange(
        isoprinosin(contacts: true),
        czech: true,
      );
      final saved = <MedicationChange>[];
      final key = GlobalKey<CalendarScreenState>();
      await _size(tester, const Size(1440, 1020));
      await _paint(
        tester,
        screen(
          key: key,
          now: medicationNow,
          sample: CalendarSnapshot([
            medicationCalendar,
          ], medicationResources(original)),
          editing: CalendarEditing(
            create: (_) async {},
            update: (_, _, _, _) async => fail('This is a plan operation'),
            saveDefaults: (_, _) async {},
            saveMedication: (change) async => saved.add(change),
          ),
        ),
        desktop: DesktopAppearance(
          family: _fontName,
          points: points,
          timeLocale: 'cs_CZ.UTF-8',
          firstWeekday: DateTime.monday,
        ),
      );
      final doses = chip('Isoprinosin 2 tbl (Anička)');
      for (var wait = 0; wait < 30 && doses.evaluate().isEmpty; wait++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pumpAndSettle();
      }
      expect(doses, findsWidgets);
      final dose = doses.first;
      Future<void> showPlan({bool picture = false}) async {
        await tester.tap(dose);
        await tester.pumpAndSettle();
        final details = find.byType(EventDetails);
        expect(
          find.descendant(
            of: details,
            matching: find.textContaining('Pro koho • Anička'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: details,
            matching: find.textContaining('MUDr. Nováková, 603 123 456'),
          ),
          findsOneWidget,
        );
        if (picture) {
          await _shot(tester, 'medication-popover-${points.toInt()}');
        }
        final edit = find.widgetWithText(OutlinedButton, 'Upravit plán léku');
        await tester.ensureVisible(edit);
        await tapText(tester, 'Upravit plán léku');
        expect(find.byType(MedicationForm), findsOneWidget);
        final from = find.widgetWithText(TextField, 'Změnit od tohoto času');
        expect(tester.widget<TextField>(from).controller!.text, '19:00');
        final stock = find.widgetWithText(
          TextFormField,
          'Zbývající jednotky v době změny',
        );
        expect(stock, findsOneWidget);
        expect(
          find.descendant(of: stock, matching: find.text('50')),
          findsOneWidget,
        );
      }

      await showPlan(picture: true);
      await tapText(tester, 'Ukončit léčbu');
      expect(find.text('Ukončování léčby'), findsOneWidget);
      expect(doses, findsNothing);
      expect(saved, isEmpty);
      await control(tester, LogicalKeyboardKey.keyZ);
      expect(find.text('Ukončování léčby'), findsNothing);
      expect(dose, findsOneWidget);
      await tester.tap(dose);
      await tester.pumpAndSettle();
      await _press(tester, LogicalKeyboardKey.delete);
      expect(find.text('Smazat tento výskyt'), findsOneWidget);
      expect(find.text('Ukončit plán od tohoto výskytu'), findsOneWidget);
      await tapText(tester, 'Smazat celý plán');
      expect(doses, findsNothing);
      await control(tester, LogicalKeyboardKey.keyZ);
      expect(dose, findsOneWidget);
      if (points == 12) {
        await showPlan();
        final stock = find.widgetWithText(
          TextFormField,
          'Zbývající jednotky v době změny',
        );
        await tester.ensureVisible(stock);
        await tester.enterText(stock, '1,5');
        await control(tester, LogicalKeyboardKey.keyS);
        expect(saved.single.state.stock.single.hundredths, 4850);
        expect(saved.single.drafts.first.dose?.fromNext, 0.5);
        saved.clear();
      }
      await showPlan();
      await tapText(tester, 'Ukončit léčbu');
      expect(await key.currentState!.flushPendingDeletes(), isTrue);
      await tester.pumpAndSettle();
      expect(saved.single.state.ended, isTrue);
      expect(saved.single.cutoff, medicationNow);
      expect(saved.single.drafts, isEmpty);
    });
  }

  testWidgets('the open month overflow reflects dose records', (tester) async {
    final calendar = medicationCalendar;
    final plan = isoprinosin(
      packs: const [
        MedicationPack(8, 2, [360, 420, 720, 1080]),
      ],
      callLead: null,
    );
    final current = ValueNotifier(
      CalendarSnapshot([calendar], medicationResources(medicationChange(plan))),
    );
    addTearDown(current.dispose);
    final now = DateTime.utc(2026, 12, 3, 11, 4);
    final saved = Completer<void>();
    final editing = CalendarEditing(
      create: (_) async {},
      update: (_, _, _, _) async {},
      saveDefaults: (_, _) async {},
      setDoseTaken: (source, taken) async {
        if (taken) await saved.future;
        final before = current.value;
        current.value = CalendarSnapshot(before.calendars, [
          for (final item in before.resources)
            if (item.href == source.resource.href)
              CalendarResource(
                calendar: item.calendar,
                href: item.href,
                etag: item.etag,
                raw: EventResource(
                  item,
                  source,
                  prague,
                ).setMedicationDoseTaken(taken, now),
              )
            else
              item,
        ]);
        return () async => current.value = before;
      },
    );
    await _size(tester, const Size(1100, 480));
    await _paint(
      tester,
      ValueListenableBuilder(
        valueListenable: current,
        builder: (_, sample, _) =>
            screen(now: now, sample: sample, editing: editing),
      ),
      locale: const Locale('en'),
    );
    final more = find.textContaining(RegExp(r'^\+\d+$'));
    await waitFor(tester, more);
    await tester.tap(more);
    await tester.pumpAndSettle();
    final noon = find.byWidgetPredicate(
      (widget) => widget is EventRow && widget.event.start.hour == 12,
    );
    Finder title(String title) =>
        find.descendant(of: noon, matching: find.text(title));
    final checkmark = title('✓ Isoprinosin 2 tbl');
    Future<void> record(String label) async {
      await tester.tap(noon);
      await tester.pumpAndSettle();
      final action = find.widgetWithText(OutlinedButton, label);
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byType(EventDetails), findsNothing);
      expect(noon, findsOneWidget);
    }

    await record('Taken');
    expect(checkmark, findsNothing);
    saved.complete();
    await tester.pumpAndSettle();
    await waitFor(tester, checkmark);
    await record('Clear dose record');
    await waitFor(tester, title('Isoprinosin 2 tbl'));
  });

  for (final (language, points) in [
    ('cs', 12.0),
    ('cs', 18.0),
    ('en', 12.0),
    ('en', 18.0),
  ]) {
    final tag = '$language-${points.toInt()}pt';
    testWidgets('dose record, focus and overview at $tag', (tester) async {
      final family = await _doseScreenshotFont(tester);
      final plan = isoprinosin();
      final original = MedicationChange.save(
        plan,
        medicationCalendar.href,
        previewMedication(
          plan,
          usage: const MedicationUsage(),
          now: medicationNow,
        ),
        MedicationText(language, language),
        id: 'dose-record-widget',
      );
      final calendar = medicationCalendar;
      final resources = medicationResources(original);
      final current = ValueNotifier(CalendarSnapshot([calendar], resources));
      addTearDown(current.dispose);
      final now = DateTime.utc(2026, 12, 3, 11, 4);
      final calls = <bool>[];
      var undos = 0;
      var offline = true;
      Object? undoError = CalendarError.network;
      final offlineMessage = language == 'cs'
          ? 'Server je nedostupný. Změny vyžadují připojení.'
          : 'The server is unavailable. Changes need a connection.';
      final editing = CalendarEditing(
        create: (_) async {},
        update: (_, _, _, _) async {},
        saveDefaults: (_, _) async {},
        saveMedication: (_) async {},
        setDoseTaken: (source, taken) async {
          if (offline) throw CalendarError.network;
          calls.add(taken);
          final snapshot = current.value;
          final raw = EventResource(
            source.resource,
            source,
            prague,
          ).setMedicationDoseTaken(taken, now);
          current.value = CalendarSnapshot(snapshot.calendars, [
            for (final item in snapshot.resources)
              if (item.href == source.resource.href)
                CalendarResource(
                  calendar: item.calendar,
                  href: item.href,
                  etag: item.etag,
                  raw: raw,
                )
              else
                item,
          ]);
          return () async {
            if (undoError case final error?) throw error;
            undos++;
            current.value = snapshot;
          };
        },
      );
      await _size(tester, const Size(1440, 1020));
      await _paint(
        tester,
        ValueListenableBuilder(
          valueListenable: current,
          builder: (_, sample, _) =>
              screen(now: now, sample: sample, editing: editing),
        ),
        font: family,
        locale: Locale(language),
        desktop: DesktopAppearance(family: family, points: points),
      );
      final cs = language == 'cs';
      final taken = cs ? 'Vzato' : 'Taken';
      final cleared = cs ? 'Záznam zrušen' : 'Dose record cleared';
      final clear = cs ? 'Zrušit záznam' : 'Clear dose record';
      final edit = cs ? 'Upravit plán léku' : 'Edit medication plan';
      final plain = chip('Isoprinosin 2 tbl');
      final marked = chip('✓ Isoprinosin 2 tbl');
      Future<void> open(Finder finder) async {
        await waitFor(tester, finder);
        await tester.tap(finder.first);
        await tester.pumpAndSettle();
        expect(find.byType(EventDetails), findsOneWidget);
      }

      Future<void> focusAction(String label) async {
        final action = find.text(label).first;
        expect(find.byTooltip('$label (Alt+V)'), findsOneWidget);
        for (
          var i = 0;
          i < 10 && !Focus.of(tester.element(action)).hasPrimaryFocus;
          i++
        ) {
          await _press(tester, LogicalKeyboardKey.tab);
        }
        expect(Focus.of(tester.element(action)).hasPrimaryFocus, isTrue);
      }

      final panel = find
          .ancestor(
            of: find.byType(EventDetails),
            matching: find.byType(OutlinedPanel),
          )
          .first;
      await open(plain);
      await focusAction(taken);
      await _shot(tester, 'vzato-action-$tag', crop: panel);
      await _press(
        tester,
        LogicalKeyboardKey.keyV,
        modifier: LogicalKeyboardKey.altLeft,
      );
      expect(find.text(offlineMessage), findsOneWidget);
      expect(calls, isEmpty);
      offline = false;
      await open(plain);
      await _press(
        tester,
        LogicalKeyboardKey.keyV,
        modifier: LogicalKeyboardKey.altLeft,
      );
      expect(calls, [true]);
      await waitFor(tester, marked);
      final markedBar = find.textContaining('$taken · Isoprinosin 2 tbl');
      expect(markedBar, findsOneWidget);
      await _shot(tester, 'vzato-undo-$tag');
      await tester.pump(const Duration(seconds: 6));
      expect(markedBar, findsNothing);
      await control(tester, LogicalKeyboardKey.keyZ);
      expect(undos, 0);

      await open(marked);
      expect(
        find.textContaining(cs ? 'Vzato dnes 12:04' : 'Taken today at 12:04'),
        findsOneWidget,
      );
      await focusAction(clear);
      await _shot(tester, 'vzato-recorded-$tag', crop: panel);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(calls, [true, false]);
      final clearBar = find.textContaining('$cleared · Isoprinosin 2 tbl');
      expect(clearBar, findsOneWidget);
      await control(tester, LogicalKeyboardKey.keyZ);
      expect(undos, 0);
      expect(find.text(offlineMessage), findsOneWidget);
      expect(clearBar, findsOneWidget);
      undoError = null;
      await control(tester, LogicalKeyboardKey.keyZ);
      expect(undos, 1);
      await open(marked);
      final editButton = find.widgetWithText(OutlinedButton, edit);
      await tester.ensureVisible(editButton);
      await tapText(tester, edit);
      await _press(
        tester,
        LogicalKeyboardKey.keyS,
        modifier: LogicalKeyboardKey.altLeft,
      );
      expect(
        find.text(cs ? '1. balení · Vzato 1 z 3' : 'Pack 1 · Taken 1 of 3 due'),
        findsOneWidget,
      );
      expect(
        find.text(
          cs ? 'Dřívější dávky bez záznamu' : 'Past doses without a record',
        ),
        findsOneWidget,
      );
      await _shot(tester, 'vzato-overview-$tag');
      expect(tester.takeException(), isNull);
    });
  }

  for (final language in ['cs', 'en']) {
    for (final size in [const Size(1100, 825), const Size(1600, 900)]) {
      final tag = '$language-${size.width.toInt()}x${size.height.toInt()}';
      testWidgets('recorded dose layout and future-day actions at $tag', (
        tester,
      ) async {
        final family = await _doseScreenshotFont(tester);
        final cs = language == 'cs';
        final now = DateTime.utc(2026, 12, 3, 5);
        final resources = medicationResources(
          medicationChange(
            isoprinosin(skips: [DateTime.utc(2026, 12, 4)]),
            czech: cs,
          ),
        );
        final current = ValueNotifier(
          CalendarSnapshot([medicationCalendar], resources),
        );
        addTearDown(current.dispose);
        List<CalendarEvent> readEvents() => EventIndex(
          current.value,
          prague,
        ).between(DateTime.utc(2026, 12, 2), DateTime.utc(2026, 12, 5));
        void replace(EventSource source, String raw) {
          current.value = CalendarSnapshot(current.value.calendars, [
            for (final item in current.value.resources)
              if (item.href == source.resource.href)
                CalendarResource(
                  calendar: item.calendar,
                  href: item.href,
                  etag: item.etag,
                  raw: raw,
                )
              else
                item,
          ]);
        }

        for (final event in readEvents().where(
          (event) => event.start.day == 2,
        )) {
          final source = event.source!;
          replace(
            source,
            EventResource(
              source.resource,
              source,
              prague,
            ).setMedicationDoseTaken(true, DateTime.utc(2026, 12, 2, 11, 4)),
          );
          final recorded = readEvents().singleWhere((other) => other.doseTaken);
          final draft = EventDraft.forEvent(recorded, prague);
          final times = draft.times;
          const shift = Duration(days: 2);
          final moved = draft.withTimes(
            EventTimes(
              times.start.add(shift),
              times.end.add(shift),
              allDay: false,
              tzid: times.tzid,
            ),
          );
          final marked = recorded.source!;
          replace(
            marked,
            EventResource(marked.resource, marked, prague)
                .mutate(
                  EventPatch(draft, moved),
                  EditScope.only,
                  now.add(shift),
                )
                .original!,
          );
        }
        for (final hour in [7, 12, 19]) {
          final event = readEvents().singleWhere(
            (event) => event.start.day == 3 && event.start.hour == hour,
          );
          final source = event.source!;
          replace(
            source,
            EventResource(
              source.resource,
              source,
              prague,
            ).setMedicationDoseTaken(true, now),
          );
        }
        var syncs = 0;
        var clears = 0;
        final editing = CalendarEditing(
          create: (_) async {},
          update: (_, _, _, _) async =>
              fail('A future-day move must be refused immediately'),
          saveDefaults: (_, _) async {},
          saveMedication: (_) async =>
              fail('Whole deletion is undone before writing'),
          setDoseTaken: (source, taken) async {
            expect(taken, isFalse);
            clears++;
            replace(
              source,
              EventResource(
                source.resource,
                source,
                prague,
              ).setMedicationDoseTaken(taken, now),
            );
            return () async => throw const PartialCalendarWrite();
          },
        );
        await _size(tester, size);
        await _paint(
          tester,
          ValueListenableBuilder(
            valueListenable: current,
            builder: (_, sample, _) => screen(
              now: now,
              sample: sample,
              editing: editing,
              sync: () => syncs++,
            ),
          ),
          font: family,
          locale: Locale(language),
          desktop: DesktopAppearance(family: family, points: 18),
        );
        Finder doseOn(int day) => find.byWidgetPredicate(
          (widget) =>
              widget is EventChip &&
              widget.event.doseTaken &&
              widget.event.start.day == day,
        );
        final today = doseOn(3);
        final later = doseOn(4);
        for (
          var attempt = 0;
          attempt < 30 && later.evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pumpAndSettle();
        }
        expect(today, findsNWidgets(3));
        final titles = monthTitle(tester, '✓ Isoprinosin 2 tbl');
        expect(
          titles.where((line) => line.startsWith('✓\u00a0Isoprinosin')).length,
          greaterThanOrEqualTo(3),
        );
        expect(titles, isNot(contains('✓…')));
        await _shot(tester, 'month-$tag');

        final drag = await tester.startGesture(
          tester.getCenter(today.first),
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveBy(const Offset(20, 0));
        await tester.pump();
        await drag.moveTo(tester.getCenter(later));
        await tester.pump();
        await drag.up();
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            cs ? 'Nejdřív zrušte záznam' : 'Clear the record first',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            cs ? 'Přesun události čeká na uložení' : 'Event move pending',
          ),
          findsNothing,
        );

        await tester.tap(today.first);
        await tester.pumpAndSettle();
        await _press(tester, LogicalKeyboardKey.delete);
        final delete = cs ? 'Smazat celý plán' : 'Delete the whole plan';
        expect(
          find.textContaining(
            cs ? '4 záznamy o vzatých dávkách' : '4 taken dose records',
          ),
          findsOneWidget,
        );
        await _shot(tester, 'delete-$tag');
        await tester.tap(find.textContaining(delete));
        await tester.pumpAndSettle();
        expect(today, findsNothing);
        await control(tester, LogicalKeyboardKey.keyZ);
        expect(today, findsNWidgets(3));

        await tester.tap(later);
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            cs ? 'Vzato včera 12:04' : RegExp(r'Taken yesterday at 12:04\s+PM'),
          ),
          findsOneWidget,
        );
        final clear = find
            .text(cs ? 'Zrušit záznam' : 'Clear dose record')
            .first;
        for (
          var i = 0;
          i < 10 && !Focus.of(tester.element(clear)).hasPrimaryFocus;
          i++
        ) {
          await _press(tester, LogicalKeyboardKey.tab);
        }
        expect(Focus.of(tester.element(clear)).hasPrimaryFocus, isTrue);
        await _shot(tester, 'future-clear-$tag');
        if (size.width == 1100) {
          await _press(tester, LogicalKeyboardKey.enter);
        } else {
          await _press(
            tester,
            LogicalKeyboardKey.keyV,
            modifier: LogicalKeyboardKey.altLeft,
          );
        }
        expect(clears, 1);
        final bar = find.textContaining(
          cs
              ? 'Záznam zrušen · Isoprinosin 2 tbl'
              : 'Dose record cleared · Isoprinosin 2 tbl',
        );
        expect(bar, findsOneWidget);
        await _shot(tester, 'undo-$tag');
        await control(tester, LogicalKeyboardKey.keyZ);
        expect(bar, findsNothing);
        expect(syncs, 1);

        await tester.tap(today.first);
        await tester.pumpAndSettle();
        await tapText(
          tester,
          cs ? 'Upravit plán léku' : 'Edit medication plan',
        );
        await _press(
          tester,
          LogicalKeyboardKey.keyS,
          modifier: LogicalKeyboardKey.altLeft,
        );
        expect(
          find.text(
            cs ? '1. balení · Vzato 3 z 3' : 'Pack 1 · Taken 3 of 3 due',
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining(cs ? '2. balení · Vzato' : 'Pack 2 · Taken'),
          findsNothing,
        );
        await _shot(tester, 'overview-$tag');
        final event = readEvents().firstWhere((event) => event.doseTaken);
        final old = DateTime.utc(2026, 12, 7);
        await tester.pumpWidget(const SizedBox.shrink());
        await _paint(
          tester,
          EventDetails(
            event,
            old,
            medication: MedicationState.read(event.source!.master),
            medicationNow: old,
          ),
          locale: Locale(language),
        );
        expect(
          find.textContaining(
            cs ? 'Vzato 3. 12. 2026 06:00' : 'Taken 12/3/2026 at 6:00',
          ),
          findsOneWidget,
        );
        if (cs) {
          final l = Dates(tester.element(find.byType(EventDetails))).l10n;
          expect(l.medicationDeleteRecords(1), 'Smaže 1 záznam o vzaté dávce');
          expect(
            l.medicationDeleteRecords(3),
            'Smaže 3 záznamy o vzatých dávkách',
          );
          expect(
            l.medicationDeleteRecords(12),
            'Smaže 12 záznamů o vzatých dávkách',
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  final planStock = find.widgetWithText(
    TextFormField,
    'Zbývající jednotky v době změny',
  );
  void showsStock(String text) => expect(
    find.descendant(of: planStock, matching: find.text(text)),
    findsOneWidget,
  );
  Future<List<MedicationChange>> paintPlan(
    WidgetTester tester,
    List<MedicationPack> packs,
  ) async {
    final saved = <MedicationChange>[];
    final original = medicationChange(
      isoprinosin(contacts: true, packs: packs),
      czech: true,
    );
    await _size(tester, const Size(1440, 1020));
    await _paint(
      tester,
      screen(
        now: medicationNow,
        sample: CalendarSnapshot([
          medicationCalendar,
        ], medicationResources(original)),
        editing: CalendarEditing(
          create: (_) async {},
          update: (_, _, _, _) async => fail('This is a plan operation'),
          saveDefaults: (_, _) async {},
          saveMedication: (change) async => saved.add(change),
        ),
      ),
      desktop: const DesktopAppearance(
        family: _fontName,
        points: 12,
        timeLocale: 'cs_CZ.UTF-8',
        firstWeekday: DateTime.monday,
      ),
    );
    final doses = chip('Isoprinosin 2 tbl (Anička)');
    for (var wait = 0; wait < 30 && doses.evaluate().isEmpty; wait++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pumpAndSettle();
    }
    return saved;
  }

  Future<void> countPlanStock(WidgetTester tester, String count) async {
    await tester.tap(chip('Isoprinosin 2 tbl (Anička)').first);
    await tester.pumpAndSettle();
    final edit = find.widgetWithText(OutlinedButton, 'Upravit plán léku');
    await tester.ensureVisible(edit);
    await tapText(tester, 'Upravit plán léku');
    await tester.ensureVisible(planStock);
    await tester.enterText(planStock, count);
    await tester.pumpAndSettle();
  }

  testWidgets('pack changes keep the shown count and the saved count equal', (
    tester,
  ) async {
    final saved = await paintPlan(tester, const [
      MedicationPack(50, 2, [420, 720, 1140]),
      MedicationPack(50, 1, [420, 720, 1140]),
      MedicationPack(50, 1, [420, 720, 1140]),
    ]);
    await countPlanStock(tester, '40');
    final continuation = find.widgetWithText(
      CalendarToggleTile,
      'Pokračovat ze stejného balení',
    );
    await tester.ensureVisible(continuation.last);
    await tester.tap(continuation.last);
    await tester.pumpAndSettle();
    expect(tester.widget<CalendarToggleTile>(continuation.last).value, isTrue);
    showsStock('40');
    await control(tester, LogicalKeyboardKey.keyS);
    expect(saved.single.state.plan.packNumbers, [0, 1, 1]);
    expect(saved.single.state.stock, [
      (at: medicationNow, pack: 0, hundredths: 1000),
    ]);
    saved.clear();

    await countPlanStock(tester, '40');
    final remove = find.byTooltip('Odebrat balení 1 (Enter)');
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    showsStock('50');
    await control(tester, LogicalKeyboardKey.keyS);
    expect(saved.single.state.plan.packs, hasLength(2));
    expect(saved.single.state.stock, isEmpty);
  });

  testWidgets('a counted box fills its dose change from the end', (
    tester,
  ) async {
    final saved = await paintPlan(tester, const [
      MedicationPack(50, 2, [420, 720, 1140]),
      MedicationPack(50, 1, [420, 720, 1140], continuesPreviousPack: true),
    ]);
    await countPlanStock(tester, 'x');
    showsStock('1. balení');
    expect(
      find.textContaining('v celém balení od nuly do jeho celkové velikosti'),
      findsOneWidget,
    );
    expect(find.text('Poznámky ke změně dávkování'), findsOneWidget);
    await tester.enterText(planStock, '70');
    await tester.pumpAndSettle();
    await control(tester, LogicalKeyboardKey.keyS);
    expect(saved.single.state.plan.packNumbers, [0, 0]);
    expect(saved.single.state.stock, [
      (at: medicationNow, pack: 0, hundredths: 3000),
    ]);
  });

  testWidgets('keyboard focuses the recovery banner and opens the plan', (
    tester,
  ) async {
    final original = medicationChange(isoprinosin(), czech: true);
    final calendar = medicationCalendar;
    final saves = <MedicationChange>[];
    await _size(tester, const Size(1440, 1020));
    await _paint(
      tester,
      screen(
        now: medicationNow,
        sample: CalendarSnapshot([calendar], medicationResources(original)),
        pendingMedicationWrites: [
          (
            id: original.state.id,
            name: original.state.plan.name,
            needsRepair: true,
          ),
        ],
        editing: CalendarEditing(
          create: (_) async {},
          update: (_, _, _, _) async {},
          saveDefaults: (_, _) async {},
          saveMedication: (change) async => saves.add(change),
          retryMedication: (_) async => fail('The conflict ended retries'),
        ),
      ),
      desktop: feedbackDesktop,
    );
    final action = find.text(
      'Plán Isoprinosin je uložený částečně. Otevřít plán',
    );
    await _press(
      tester,
      LogicalKeyboardKey.keyP,
      modifier: LogicalKeyboardKey.altLeft,
    );
    expect(Focus.of(tester.element(action)).hasFocus, isTrue);
    await _shot(tester, 'medication-recovery-focus-18');
    await _press(tester, LogicalKeyboardKey.enter);
    expect(find.byType(MedicationForm), findsOneWidget);
    await control(tester, LogicalKeyboardKey.keyS);
    expect(saves.single.state.id, original.state.id);
    expect(saves.single.state.revision, 2);
  });

  for (final conflict in [false, true]) {
    testWidgets(
      'medication saves a localized unit and retries a partial save (conflict: $conflict)',
      (tester) async {
        final attempts = <MedicationChange>[];
        final retried = <String>[];
        await _size(tester);
        await _paint(
          tester,
          screen(
            now: medicationNow,
            sample: CalendarSnapshot([medicationCalendar], []),
            editing: CalendarEditing(
              create: (_) async {},
              update: (_, _, _, _) async {},
              saveDefaults: (_, _) async {},
              saveMedication: (change) async {
                attempts.add(change);
                throw PartialCalendarWrite(
                  planId: change.state.id,
                  present: [medicationCalendar.href.resolve('dose.ics')],
                  unconfirmed: [medicationCalendar.href.resolve('call.ics')],
                );
              },
              retryMedication: (id) async {
                retried.add(id);
                if (conflict) {
                  throw MedicationRepairRequired(
                    PartialCalendarWrite(planId: id),
                    canReopen: false,
                  );
                }
              },
            ),
          ),
        );
        await control(tester, LogicalKeyboardKey.keyN);
        await tapText(tester, 'Upravit podrobnosti');
        await _press(
          tester,
          LogicalKeyboardKey.keyT,
          modifier: LogicalKeyboardKey.altLeft,
        );
        await tapText(tester, 'Lék');
        final name = find.widgetWithText(TextField, 'Název léku');
        await tester.enterText(name, 'Isoprinosin');
        await tester.ensureVisible(find.byTooltip('Jednotka'));
        await tester.tap(find.byTooltip('Jednotka'));
        await tester.pumpAndSettle();
        await tapText(tester, 'tableta');
        final dose = find.widgetWithText(TextField, 'Jednotek na dávku');
        await tester.ensureVisible(dose);
        await tester.enterText(dose, '2');
        await control(tester, LogicalKeyboardKey.keyS);
        expect(attempts.single.drafts.first.title, 'Isoprinosin 2 tablety');
        expect(find.textContaining('/dose.ics'), findsOneWidget);
        expect(find.textContaining('/call.ics'), findsOneWidget);
        expect(find.text('Opakovat uložení'), findsOneWidget);
        await control(tester, LogicalKeyboardKey.keyS);
        expect(retried, [attempts.single.state.id]);
        expect(find.byType(MedicationForm), findsNothing);
        if (conflict) {
          expect(
            find.textContaining('už nezbývá žádná událost'),
            findsOneWidget,
          );
          expect(find.text('Opakovat uložení'), findsNothing);
        }
      },
    );
  }

  testWidgets('holding Cancel shows Esc and keeps the draft in the editor', (
    tester,
  ) async {
    await paintFeedback(tester, editing: canEdit);
    await control(tester, LogicalKeyboardKey.keyN);
    await tester.enterText(find.byType(TextField), 'Dentist');
    await tapText(tester, 'Edit Details');
    await _hold(tester, find.text('Cancel'));
    expect(find.byType(EventEditor), findsOneWidget);
    expect(find.text('Dentist'), findsOneWidget);
    expect(find.text('Esc'), findsOneWidget);
  }, variant: linux);

  testWidgets('Esc closes dialogs but asks before dropping unsaved edits', (
    tester,
  ) async {
    final created = <EventDraft>[];
    await paintFeedback(
      tester,
      editing: CalendarEditing(
        create: (draft) async => created.add(draft),
        update: (_, _, _, _) async {},
        saveDefaults: (_, _) async {},
      ),
    );
    final editor = find.byType(EventEditor);
    final question = find.text('Discard your changes to this event?');
    await control(tester, LogicalKeyboardKey.keyN);
    await tester.tap(find.text('Edit Details'));
    await tester.pumpAndSettle();
    expect(editor, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(editor, findsNothing);

    await control(tester, LogicalKeyboardKey.keyN);
    await tester.enterText(find.byType(TextField), 'Dentist');
    await tester.tap(find.text('Edit Details'));
    await tester.pumpAndSettle();
    await _press(tester, LogicalKeyboardKey.escape);
    expect(question, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.enter);
    expect(question, findsNothing);
    expect(editor, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(question, findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(question, findsNothing);
    expect(editor, findsOneWidget);
    await _press(
      tester,
      LogicalKeyboardKey.enter,
      modifier: LogicalKeyboardKey.controlLeft,
    );
    expect(editor, findsNothing);
    expect(created.single.title, 'Dentist');

    await control(tester, LogicalKeyboardKey.keyN);
    await tester.enterText(find.byType(TextField), 'Gym');
    await tester.tap(find.text('Edit Details'));
    await tester.pumpAndSettle();
    await _press(tester, LogicalKeyboardKey.escape);
    await tester.tap(find.text('Discard my changes'));
    await tester.pumpAndSettle();
    expect(editor, findsNothing);
    expect(created, hasLength(1));
  });

  Future<void> hover(WidgetTester tester, Finder target) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(target.hitTestable()));
    await tester.pumpAndSettle(const Duration(milliseconds: 600));
  }

  testWidgets(
    'one Esc leaves a focused month event with a header tooltip open',
    (tester) async {
      await paintFeedback(tester);
      expect(find.byType(Tooltip), findsNothing);
      await _press(tester, LogicalKeyboardKey.tab);
      expect(focusedEvent(), 'Tankování');
      final tooltip = find.text('Toggle sidebar (F9)');
      await hover(tester, find.byIcon(Icons.view_sidebar_outlined));
      expect(tooltip, findsOneWidget);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(tooltip, findsNothing);
      expect(focusLabel(), 'calendar');
    },
    variant: linux,
  );

  group('shortcut list', () {
    final table = find.byKey(const Key('shortcuts-table'));
    final field = find.byType(TextField);
    final title = find.descendant(
      of: find.byType(DialogHeader),
      matching: find.text('Keyboard shortcuts'),
    );

    EditableText editor(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText));

    Future<void> type(WidgetTester tester, String query) async {
      expect(editor(tester).focusNode.hasPrimaryFocus, isTrue);
      tester.testTextInput.enterText(query);
      await tester.pumpAndSettle();
    }

    List<String> cells(WidgetTester tester) => tester
        .widgetList<Text>(
          find.descendant(of: table, matching: find.byType(Text)),
        )
        .map((cell) => cell.data!)
        .toList();

    Future<void> open(WidgetTester tester, {bool czech = false}) async {
      await paintFeedback(
        tester,
        editing: canEdit,
        size: const Size(1200, 720),
        locale: Locale(czech ? 'cs' : 'en'),
      );
      await GtkKeyboard(tester).chord(GtkKey.enQuestion, shift: true);
    }

    group('Ctrl+? with the events GTK sends', () {
      for (final (name, key, shift) in [
        ('Shift+/ on the English layout', GtkKey.enQuestion, true),
        ('Shift+, on the Czech layout', GtkKey.czQuestion, true),
        ('Shift+ú, the Czech slash', GtkKey.czSlash, true),
        ('a layout with ? on the base level', GtkKey.enQuestion, false),
      ]) {
        testWidgets(name, (tester) async {
          await paintFeedback(tester);
          final keyboard = GtkKeyboard(tester);
          await keyboard.chord(key, shift: shift);
          expect(table, findsOneWidget);
          await type(tester, 'sync');
          await keyboard.chord(key, shift: shift);
          expect(field, findsNothing);
          expect(table, findsNothing);
        }, variant: linux);
      }

      testWidgets('ignores plain ?, Ctrl+/ and key repeats', (tester) async {
        await paintFeedback(tester);
        final keyboard = GtkKeyboard(tester);
        await keyboard.chord(GtkKey.enQuestion, control: false, shift: true);
        await keyboard.chord(GtkKey.czSlash);
        expect(table, findsNothing);
        await keyboard.chord(GtkKey.enQuestion, shift: true, repeats: 3);
        expect(table, findsOneWidget);
        await _press(tester, LogicalKeyboardKey.escape);
        expect(table, findsNothing);
      }, variant: linux);
    });

    testWidgets('typing matches labels and keys and hides empty sections', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('Filter shortcuts'), findsOneWidget);
      expect(editor(tester).controller.text, isEmpty);
      final all = cells(tester);
      await type(tester, 'sYnC');
      expect(cells(tester), ['Sync calendars', 'F5 / Ctrl+R']);
      await type(tester, 'ctrl+g');
      expect(cells(tester), ['Go to date', 'Ctrl+G']);
      await type(tester, '   ');
      expect(cells(tester), all);
      await type(tester, 'reminders');
      expect(cells(tester), all.sublist(all.indexOf('Reminders')));
      await type(tester, '  ctrl+z   reminders ');
      expect(cells(tester), [
        'Reminders',
        '',
        'Undo the last reminder action',
        'Ctrl+Z',
      ]);
      await type(tester, '');
      expect(cells(tester), all);
    }, variant: linux);

    testWidgets('Czech labels match without accents', (tester) async {
      await open(tester, czech: true);
      expect(find.text('Filtrovat zkratky'), findsOneWidget);
      await type(tester, 'DATUM prejit');
      expect(cells(tester), ['Přejít na datum', 'Ctrl+G']);
    }, variant: linux);

    testWidgets('the title and filter stay put as the list shrinks', (
      tester,
    ) async {
      await open(tester);
      final panel = find.ancestor(
        of: table,
        matching: find.byType(OutlinedPanel),
      );
      final bounds = tester.getRect(panel);
      final heading = tester.getRect(title);
      final filter = tester.getRect(field);
      expect(bounds.width, scaledExtent(tester.element(panel), 545));
      await _press(tester, LogicalKeyboardKey.pageDown);
      expect(tester.getRect(field), filter);
      await type(tester, 'sync');
      expect(tester.getSize(panel).height, lessThan(bounds.height));
      expect(tester.getRect(title), heading);
      expect(tester.getRect(field), filter);
      await type(tester, 'sync xyzzy');
      expect(find.text('No matching shortcuts'), findsOneWidget);
      expect(table, findsNothing);
      expect(tester.getRect(title), heading);
      expect(tester.getRect(field), filter);
    }, variant: linux);

    testWidgets('arrows and pages scroll while Home and End edit the filter', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'e');
      final scroll = Scrollable.of(tester.element(table)).position;
      await _press(tester, LogicalKeyboardKey.arrowDown);
      final line = scroll.pixels;
      expect(line, greaterThan(0));
      await _press(tester, LogicalKeyboardKey.pageDown);
      final page = scroll.pixels - line;
      expect(page, greaterThan(scroll.viewportDimension / 2));
      await _press(tester, LogicalKeyboardKey.home);
      expect(editor(tester).controller.selection.extentOffset, 0);
      await _press(tester, LogicalKeyboardKey.end);
      expect(editor(tester).controller.selection.extentOffset, 1);
      expect(scroll.pixels, closeTo(page + line, .01));
      await _press(tester, LogicalKeyboardKey.pageUp);
      expect(scroll.pixels, closeTo(line, .01));
      await _press(tester, LogicalKeyboardKey.arrowUp);
      expect(scroll.pixels, closeTo(0, .01));
      expect(editor(tester).focusNode.hasPrimaryFocus, isTrue);
    }, variant: linux);

    testWidgets('Tab, Enter and the mouse work with the filter and Close', (
      tester,
    ) async {
      await open(tester);
      await submit(tester);
      expect(editor(tester).focusNode.hasPrimaryFocus, isTrue);
      await _press(tester, LogicalKeyboardKey.tab);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<CloseDialogButton>(),
        isNotNull,
      );
      final scroll = Scrollable.of(tester.element(table)).position;
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(scroll.pixels, greaterThan(0));
      await _press(tester, LogicalKeyboardKey.tab);
      await type(tester, 'ctrl');
      expect(scroll.pixels, 0);
      await _wheel(tester, tester.getCenter(find.text('Ctrl+,')), 100);
      expect(scroll.pixels, greaterThan(0));
      await tester.tap(
        find.byType(CloseDialogButton),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(field, findsNothing);
    }, variant: linux);

    testWidgets('one Esc closes the shortcut list with its tooltip open', (
      tester,
    ) async {
      await open(tester);
      await hover(tester, find.byTooltip('Close (Esc)'));
      expect(find.text('Close (Esc)'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(table, findsNothing);
    }, variant: linux);

    testWidgets('one Escape closes a nonempty filter and it reopens empty', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'ctrl+g');
      await _press(tester, LogicalKeyboardKey.escape);
      expect(field, findsNothing);
      await GtkKeyboard(tester).chord(GtkKey.enQuestion, shift: true);
      expect(editor(tester).controller.text, isEmpty);
    }, variant: linux);

    testWidgets(
      'clicks on the title and rows leave the filter ready for typing',
      (tester) async {
        await open(tester);
        await tester.tap(title, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        await type(tester, 'sync');
        await tester.tap(
          find.text('Sync calendars'),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await type(tester, 'ctrl+g');
        expect(cells(tester), ['Go to date', 'Ctrl+G']);
      },
      variant: linux,
    );

    testWidgets('keys pressed before the list has the focus stay out', (
      tester,
    ) async {
      await paintFeedback(tester, editing: canEdit);
      await _press(tester, LogicalKeyboardKey.tab);
      expect(focusedEvent(), 'Tankování');
      final keyboard = GtkKeyboard(tester);
      await keyboard.chord(GtkKey.enQuestion, shift: true, settle: false);
      await keyboard.chord(GtkKey.delete, control: false);
      expect(table, findsOneWidget);
      expect(find.text('Event deleted'), findsNothing);
    }, variant: linux);

    testWidgets('large text in a short window still shows a row', (
      tester,
    ) async {
      await _size(tester, const Size(640, 480));
      await _paint(
        tester,
        // February has no holiday that overflows its day cell at this size.
        screen(editing: canEdit, now: DateTime.utc(2026, 2, 10, 13, 30)),
        desktop: const DesktopAppearance(
          family: _fontName,
          points: 18,
          textScale: 2,
        ),
      );
      await GtkKeyboard(tester).chord(GtkKey.czQuestion, shift: true);
      expect(
        Scrollable.of(tester.element(table)).position.viewportDimension,
        greaterThanOrEqualTo(tester.getSize(find.text('Ctrl+N')).height),
      );
    }, variant: linux);
  });

  for (final (width, points) in [
    (1440.0, 12.0),
    (1440.0, 18.0),
    (640.0, 18.0),
  ]) {
    final tag = '${width.toInt()}-${points.toInt()}pt';
    testWidgets('shortcut keys share one column at $tag', (tester) async {
      await _size(tester, Size(width, 900));
      await _paint(
        tester,
        screen(
          editing: CalendarEditing(
            create: canEdit.create,
            update: canEdit.update,
            saveDefaults: canEdit.saveDefaults,
            setDoseTaken: (_, _) async => null,
          ),
          createCalendar: (name) async => CalendarInfo(
            href: _local.resolve('new/'),
            name: name,
            readOnly: false,
          ),
        ),
        locale: const Locale('en'),
        desktop: DesktopAppearance(
          points: points,
          timeLocale: feedbackDesktop.timeLocale,
          firstWeekday: feedbackDesktop.firstWeekday,
        ),
      );
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keyboard shortcuts'));
      await tester.pumpAndSettle();

      final table = find.byKey(const Key('shortcuts-table'));
      final texts = find.descendant(of: table, matching: find.byType(Text));
      final count = texts.evaluate().length;
      expect(count, 74);
      expect(find.text("Done, don't remind again"), findsOneWidget);
      expect(find.text('Shift+Enter'), findsOneWidget);
      expect(find.text('Snooze for 5 / 15 / 30 / 60 minutes'), findsOneWidget);
      expect(find.text('Close a dose without recording it'), findsOneWidget);
      expect(find.text('Record or clear a dose'), findsOneWidget);
      expect(find.text('Alt+V'), findsOneWidget);
      expect(
        find.descendant(of: table, matching: find.byType(TextButton)),
        findsNothing,
      );
      final keyLeft = tester.getTopLeft(texts.at(1)).dx;
      final tableRight = tester.getTopRight(table).dx;
      for (var i = 0; i < count; i += 2) {
        final label = tester.getRect(texts.at(i));
        final key = tester.getRect(texts.at(i + 1));
        expect(
          tester.widget<Text>(texts.at(i + 1)).style?.fontWeight,
          FontWeight.w700,
        );
        expect(key.left, closeTo(keyLeft, 0.01));
        expect(key.right, lessThanOrEqualTo(tableRight + 0.01));
        expect(label.right, lessThanOrEqualTo(key.left));
        if (tester.widget<Text>(texts.at(i + 1)).data!.isNotEmpty) {
          expect(key.top, closeTo(label.top, 1));
        } else {
          expect(
            tester.widget<Text>(texts.at(i)).style?.fontWeight,
            FontWeight.w700,
          );
        }
      }
      expect(tester.widget<Text>(texts.at(0)).data, 'Settings');
      expect(tester.widget<Text>(texts.at(1)).data, 'Ctrl+,');
      final panel = tester.getRect(find.byType(OutlinedPanel).last);
      expect(panel.left, greaterThanOrEqualTo(0));
      expect(panel.right, lessThanOrEqualTo(width));
      await _shot(
        tester,
        'shortcuts-$tag',
        crop: find.byType(OutlinedPanel).last,
      );
      final list = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(OutlinedPanel).last,
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      if (list.maxScrollExtent > 0) {
        await _press(tester, LogicalKeyboardKey.pageDown);
        expect(list.pixels, greaterThan(0));
      }
    });
  }

  CalendarSnapshot decemberSample() {
    final personal = CalendarInfo(
      href: _local.resolve('personal/'),
      name: 'Osobní',
      color: '#2563EB',
    );
    final work = CalendarInfo(
      href: _local.resolve('work/'),
      name: 'Práce',
      color: '#B45309',
    );
    final family = CalendarInfo(
      href: _local.resolve('family/'),
      name: 'Rodina',
      color: '#15803D',
    );
    final items = <(CalendarInfo, String, List<String>)>[
      (
        work,
        'Porada',
        [
          'DTSTART;TZID=Europe/Prague:20261215T093000',
          'DTEND;TZID=Europe/Prague:20261215T103000',
        ],
      ),
      (
        personal,
        'Knihovna',
        [
          'DTSTART;TZID=Europe/Prague:20261217T163000',
          'DTEND;TZID=Europe/Prague:20261217T173000',
        ],
      ),
      (
        family,
        'Výlet na hory',
        ['DTSTART;VALUE=DATE:20261219', 'DTEND;VALUE=DATE:20261221'],
      ),
      (
        work,
        'Sprint',
        [
          'DTSTART;TZID=Europe/Prague:20261221T100000',
          'DTEND;TZID=Europe/Prague:20261221T110000',
        ],
      ),
      (
        family,
        'Nákup dárků',
        [
          'DTSTART;TZID=Europe/Prague:20261222T130000',
          'DTEND;TZID=Europe/Prague:20261222T143000',
        ],
      ),
      (
        family,
        'Štědrovečerní večeře',
        [
          'DTSTART;TZID=Europe/Prague:20261224T170000',
          'DTEND;TZID=Europe/Prague:20261224T190000',
        ],
      ),
      (
        family,
        'Oběd u babičky',
        [
          'DTSTART;TZID=Europe/Prague:20261225T120000',
          'DTEND;TZID=Europe/Prague:20261225T140000',
        ],
      ),
      (
        work,
        'Dovolená',
        ['DTSTART;VALUE=DATE:20261228', 'DTEND;VALUE=DATE:20261231'],
      ),
    ];
    return CalendarSnapshot(
      [personal, work, family],
      [
        for (final (i, (cal, title, lines)) in items.indexed)
          CalendarResource(
            calendar: cal.href,
            href: cal.href.resolve('dec-$i.ics'),
            etag: '"d$i"',
            raw: vcalendar(vevent('dec-$i', ['SUMMARY:$title', ...lines])),
          ),
      ],
    );
  }

  for (final (tag, size, points) in [
    ('12pt', const Size(1440, 900), 12.0),
    ('18pt', const Size(1568, 846), 18.0),
  ]) {
    testWidgets(
      'highlights weekends and Czech holidays across month, week, mini-month and agenda at $tag',
      (tester) async {
        await _size(tester, size);
        final desktop = DesktopAppearance(
          family: 'Liberation Sans',
          points: points,
          messages: 'cs_CZ.UTF-8',
          timeLocale: 'cs_CZ.UTF-8',
          firstWeekday: DateTime.monday,
          minimumDays: 4,
        );
        final prefs = ValueNotifier(
          CalendarPreferences(points == 18 ? {'monthZoom': '1'} : const {}),
        );
        addTearDown(prefs.dispose);
        await _paint(
          tester,
          screen(sample: decemberSample(), now: DateTime.utc(2026, 12, 15, 10)),
          desktop: desktop,
          preferences: prefs,
          savePreferences: _storeIn(prefs),
        );

        // Month view: holiday badges appear for Dec 24, 25, 26 and trailing Jan 1.
        final month = find.byType(MonthView);
        for (final label in [
          'Štědrý den',
          '1. svátek vánoční',
          '2. svátek vánoční',
          'Nový rok',
        ]) {
          expect(
            find.descendant(of: month, matching: find.text(label)),
            findsOneWidget,
          );
        }
        // Weekend all-day bar uses crisp lightSurface while workday bar keeps wash.
        expect(
          tester.widget<EventChip>(chip('Výlet na hory')).lightSurface,
          isTrue,
        );
        expect(
          tester.widget<EventChip>(chip('Dovolená')).lightSurface,
          isFalse,
        );
        // Non-working day cells (weekends + holidays) use nonWorkingWash.
        final nonWorkingCells = find.descendant(
          of: month,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).color == nonWorkingWash,
          ),
        );
        // 6 rows * 2 weekend days + Dec 24, Dec 25, Jan 1 (weekdays) = 15 cells.
        expect(nonWorkingCells, findsNWidgets(15));
        // Sidebar mini-month also highlights weekends and holidays with nonWorkingWash.
        final sidebar = find.byKey(const Key('calendar-sidebar'));
        final miniNonWorking = find.descendant(
          of: sidebar,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).color == nonWorkingWash,
          ),
        );
        expect(miniNonWorking, findsNWidgets(15));
        await _shot(tester, 'non-working-month-$tag');

        // Selecting a holiday switches cell fill to rule while keeping its badge visible.
        await tester.tap(
          find.descendant(of: month, matching: find.text('24')).first,
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: month, matching: find.text('Štědrý den')),
          findsOneWidget,
        );
        expect(nonWorkingCells, findsNWidgets(14));

        // Switch to Week view (selected = Dec 24 -> Christmas week Dec 21-27).
        await _press(
          tester,
          LogicalKeyboardKey.digit2,
          modifier: LogicalKeyboardKey.altLeft,
        );
        expect(find.byType(WeekView), findsOneWidget);
        final header = find.byKey(const Key('week-day-header'));
        for (final label in [
          'Štědrý den',
          '1. svátek vánoční',
          '2. svátek vánoční',
        ]) {
          expect(
            find.descendant(of: header, matching: find.text(label)),
            findsOneWidget,
          );
        }
        expect(
          tester.widget<EventChip>(chip('Štědrovečerní večeře')).lightSurface,
          isTrue,
        );
        expect(tester.widget<EventChip>(chip('Sprint')).lightSurface, isFalse);
        await _shot(tester, 'non-working-week-$tag');

        // Switch to Agenda view (shows holidays with full badge even when empty).
        await _press(
          tester,
          LogicalKeyboardKey.digit3,
          modifier: LogicalKeyboardKey.altLeft,
        );
        expect(find.byType(AgendaView), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AgendaView),
            matching: find.text('Štědrý den'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AgendaView),
            matching: find.text('2. svátek vánoční'),
          ),
          findsOneWidget,
        );
        expect(
          find.text('V tomto období nejsou žádné nadcházející události'),
          findsNothing,
        );
        await _shot(tester, 'non-working-agenda-$tag');
      },
    );
  }

  testWidgets(
    'handles today on a public holiday and narrow month cells without overflow',
    (tester) async {
      await _size(tester, const Size(640, 900));
      const mixedDesktop = DesktopAppearance(
        family: 'Liberation Sans',
        points: 18,
        messages: 'en_US.UTF-8',
        timeLocale: 'cs_CZ.UTF-8',
        firstWeekday: DateTime.monday,
        minimumDays: 4,
      );
      await _paint(
        tester,
        screen(sample: decemberSample(), now: DateTime.utc(2026, 12, 24, 10)),
        locale: const Locale('en'),
        desktop: mixedDesktop,
      );
      expect(tester.takeException(), isNull);
      await _shot(tester, 'non-working-month-narrow-18pt');

      // Mixed locale (English UI + Czech date format) keeps holiday labels in Czech
      // to match the Czech month/weekday names.
      await _size(tester, const Size(1440, 900));
      await _press(
        tester,
        LogicalKeyboardKey.digit2,
        modifier: LogicalKeyboardKey.altLeft,
      );
      final dayHeader = find.byKey(const Key('week-day-header'));
      final todayBadge = find.descendant(
        of: dayHeader,
        matching: find.byWidgetPredicate(
          (w) => w is HolidayBadge && w.inverted,
        ),
      );
      expect(todayBadge, findsOneWidget);
      expect(
        find.descendant(of: dayHeader, matching: find.text('Štědrý den')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('mini-today-holiday-underline')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await _shot(tester, 'non-working-week-today-holiday-mixed');

      // Pure English date locale renders English holiday names alongside English weekdays.
      const englishDesktop = DesktopAppearance(
        family: 'Liberation Sans',
        points: 18,
        messages: 'en_US.UTF-8',
        timeLocale: 'en_US.UTF-8',
        firstWeekday: DateTime.monday,
        minimumDays: 4,
      );
      await _paint(
        tester,
        screen(sample: decemberSample(), now: DateTime.utc(2026, 12, 24, 10)),
        locale: const Locale('en'),
        desktop: englishDesktop,
      );
      await _press(
        tester,
        LogicalKeyboardKey.digit2,
        modifier: LogicalKeyboardKey.altLeft,
      );
      expect(
        find.descendant(of: dayHeader, matching: find.text('Christmas Eve')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await _shot(tester, 'non-working-week-today-holiday-en');
    },
  );

  testWidgets(
    'month holiday underline never overlaps the first all-day event bar at 12pt, 18pt and 24pt',
    (tester) async {
      final cal = CalendarInfo(
        href: _local.resolve('personal/'),
        name: 'Kalendář',
      );
      final sample = CalendarSnapshot(
        [cal],
        [
          CalendarResource(
            calendar: cal.href,
            href: cal.href.resolve('eve.ics'),
            etag: '"e1"',
            raw: vcalendar(
              vevent('eve', [
                'SUMMARY:Celodenní akce',
                'DTSTART;VALUE=DATE:20261224',
                'DTEND;VALUE=DATE:20261225',
              ]),
            ),
          ),
        ],
      );
      for (final points in [12.0, 18.0, 24.0]) {
        await _size(tester, const Size(1568, 900));
        await _paint(
          tester,
          screen(sample: sample, now: DateTime.utc(2026, 12, 15, 10)),
          desktop: DesktopAppearance(
            family: 'Liberation Sans',
            points: points,
            messages: 'cs_CZ.UTF-8',
            timeLocale: 'cs_CZ.UTF-8',
            firstWeekday: DateTime.monday,
            minimumDays: 4,
          ),
        );
        final holidayHeader = find.byKey(
          const Key('month-holiday-header-2026-12-24'),
        );
        final eventBar = chip('Celodenní akce');
        expect(holidayHeader, findsOneWidget);
        expect(eventBar, findsOneWidget);
        expect(
          tester.getRect(holidayHeader).bottom,
          lessThanOrEqualTo(tester.getRect(eventBar).top + 0.01),
          reason: 'overlap at ${points}pt',
        );
      }
    },
  );

  testWidgets(
    'week view keeps hourly grid visible at 24pt on a holiday week with all-day bars',
    (tester) async {
      final cal = CalendarInfo(
        href: _local.resolve('personal/'),
        name: 'Kalendář',
      );
      for (final (size, count) in [
        (const Size(640, 480), 2),
        (const Size(640, 510), 3),
      ]) {
        final sample = CalendarSnapshot(
          [cal],
          [
            for (var i = 0; i < count; i++)
              CalendarResource(
                calendar: cal.href,
                href: cal.href.resolve('allday-$i.ics'),
                etag: '"a$i"',
                raw: vcalendar(
                  vevent('allday-$i', [
                    'SUMMARY:Celodenní $i',
                    'DTSTART;VALUE=DATE:20261224',
                    'DTEND;VALUE=DATE:20261225',
                  ]),
                ),
              ),
          ],
        );
        await _size(tester, size);
        await _paint(
          tester,
          screen(sample: sample, now: DateTime.utc(2026, 12, 24, 10)),
          desktop: const DesktopAppearance(
            family: 'Liberation Sans',
            points: 24,
            messages: 'cs_CZ.UTF-8',
            timeLocale: 'cs_CZ.UTF-8',
            firstWeekday: DateTime.monday,
            minimumDays: 4,
          ),
        );
        await _press(
          tester,
          LogicalKeyboardKey.digit2,
          modifier: LogicalKeyboardKey.altLeft,
        );
        expect(tester.takeException(), isNull);
        final dayHeader = find.byKey(const Key('week-day-header'));
        // Compact holiday header omits the badge so the hourly grid keeps space.
        expect(
          find.descendant(of: dayHeader, matching: find.byType(HolidayBadge)),
          findsNothing,
        );
        expect(tester.getSize(grid(WeekView)).height, greaterThan(0));
      }
    },
  );

  testWidgets(
    'selecting a holiday with Enter in the agenda week strip preserves keyboard focus',
    (tester) async {
      await _size(tester, const Size(1440, 900));
      await _paint(
        tester,
        screen(sample: decemberSample(), now: DateTime.utc(2026, 12, 23, 10)),
        desktop: const DesktopAppearance(
          family: 'Liberation Sans',
          points: 12,
          messages: 'cs_CZ.UTF-8',
          timeLocale: 'cs_CZ.UTF-8',
          firstWeekday: DateTime.monday,
          minimumDays: 4,
        ),
      );
      await _press(
        tester,
        LogicalKeyboardKey.digit3,
        modifier: LogicalKeyboardKey.altLeft,
      );
      final strip = find.byKey(const Key('agenda-week-days'));
      FocusNode dayFocus(String day) => Focus.of(
        tester.element(find.descendant(of: strip, matching: find.text(day))),
      );

      dayFocus('23').requestFocus();
      await tester.pumpAndSettle();
      expect(dayFocus('23').hasPrimaryFocus, isTrue);

      await _press(tester, LogicalKeyboardKey.enter);
      expect(dayFocus('23').hasPrimaryFocus, isTrue);

      await _press(tester, LogicalKeyboardKey.tab);
      expect(dayFocus('24').hasPrimaryFocus, isTrue);

      await _press(tester, LogicalKeyboardKey.enter);
      expect(dayFocus('24').hasPrimaryFocus, isTrue);

      await _press(tester, LogicalKeyboardKey.tab);
      expect(dayFocus('25').hasPrimaryFocus, isTrue);
    },
  );
}
