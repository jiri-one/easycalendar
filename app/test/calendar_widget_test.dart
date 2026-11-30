import 'dart:io';
import 'dart:ui' as ui;

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/main.dart';
import 'package:easycalendar/ui/account_screen.dart';
import 'package:easycalendar/ui/calendar_screen.dart';
import 'package:easycalendar/ui/calendar_views.dart';
import 'package:easycalendar/ui/event_popover.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'support/ical_fixtures.dart';

const _shots = String.fromEnvironment('EASYCALENDAR_SCREENSHOTS');
const _fontName = 'EasyCalendar Test';
const _fontDir = String.fromEnvironment(
  'EASYCALENDAR_FONT_DIR',
  defaultValue: '/usr/share/fonts/noto',
);
final _frame = GlobalKey();
final _now = DateTime.utc(2026, 9, 16, 9, 20);
final _local = Uri.parse('http://127.0.0.1:18142/easycalendar/');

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

Future<void> _paint(
  WidgetTester tester,
  Widget child, {
  Locale locale = const Locale('cs'),
  VoidCallback? onClose,
}) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: _frame,
      child: EasyCalendarApp(
        home: child,
        font: _shots.isEmpty ? null : _fontName,
        locale: locale,
        onClose: onClose,
      ),
    ),
  );
  await tester.pumpAndSettle();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late tz.Location prague;
  setUpAll(() async {
    zones.initializeTimeZones();
    prague = tz.getLocation('Europe/Prague');
    if (_shots.isNotEmpty) {
      final font = FontLoader(_fontName);
      for (final weight in ['Regular', 'Bold']) {
        font.addFont(
          File('$_fontDir/NotoSans-$weight.ttf')
              .readAsBytes()
              .then((bytes) => ByteData.sublistView(bytes)),
        );
      }
      await font.load();
      final icons = FontLoader('MaterialIcons');
      icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    }
  });

  CalendarScreen screen({
    VoidCallback? sync,
    void Function(Uri, bool)? toggle,
  }) {
    final snapshot = _sample();
    return CalendarScreen(
      index: EventIndex(snapshot, prague),
      calendars: snapshot.calendars,
      sync: sync ?? () {},
      toggleCalendar: toggle ?? (_, _) {},
      openAccount: () {},
      now: () => _now,
      status: SyncStatus.done,
    );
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
    expect(find.text('Školení v Brně'), findsOneWidget);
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
    await _shot(tester, 'overflow');
    await tester.tap(find.byTooltip('Zavřít'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Konzultace k rozpočtu'));
    await tester.pumpAndSettle();
    expect(find.byType(EventDetails), findsOneWidget);
    expect(find.text('Zítra, 14:00–15:00'), findsOneWidget);
    expect(find.text('Zasedací místnost B'), findsOneWidget);
    await _shot(tester, 'event-popover');
    await tester.tap(find.byTooltip('Zavřít'));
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
      var closeCalls = 0;
      await _paint(
        tester,
        screen(sync: () => synchronizations++),
        onClose: () => closeCalls++,
      );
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
      expect(find.text('Říjen 2026'), findsNWidgets(2));
      await _press(tester, LogicalKeyboardKey.home);
      expect(find.text('Září 2026'), findsNWidgets(2));
      await _press(tester, LogicalKeyboardKey.f10);
      expect(find.text('Účet CalDAV'), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.escape);
      await _press(
        tester,
        LogicalKeyboardKey.keyW,
        modifier: LogicalKeyboardKey.controlLeft,
      );
      expect(closeCalls, 1);
    },
  );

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
    await tester.tap(find.text('Připojit'));
    await tester.pumpAndSettle();
    expect(account, (_local, 'lokální-test', 'test-only'));
  });

  testWidgets('shows the English UI at the minimum desktop size', (
    tester,
  ) async {
    await _size(tester, const Size(640, 480));
    await _paint(tester, screen(), locale: const Locale('en', 'US'));
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('September 2026'), findsNWidgets(2));
    expect(find.text('Sun'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
