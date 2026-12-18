import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show AsyncCallback;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/calendar_preferences.dart';
import '../core/czech_holidays.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import '../core/medication_edit.dart';
import '../core/medication_metadata.dart';
import '../data/cache.dart';
import '../data/event_writer.dart';
import '../platform/desktop.dart';
import '../core/calendar_time.dart';
import '../core/event_index.dart';
import '../core/event_edit.dart';
import '../core/event_mutation.dart';
import 'event_editor.dart';
import 'event_reminders.dart';
import 'calendar_views.dart';
import 'calendar_display.dart';
import 'calendar_file_dialog.dart';
import 'calendar_management.dart';
import 'settings_screen.dart';
import 'event_popover.dart';
import 'invitation_dialog.dart';
import 'presentation.dart';
import 'reminder_card.dart' show doneForGoodKeys;
import 'shortcut_list.dart';
import 'window_header.dart';

class CalendarEditing {
  const CalendarEditing({
    required this.create,
    required this.update,
    required this.saveDefaults,
    this.defaults = const ([], []),
    this.lastCalendar,
    this.saveMedication,
    this.retryMedication,
    this.setDoseTaken,
  });

  final Future<void> Function(EventDraft) create;
  final Future<void> Function(EventSource, EventPatch?, EditScope, bool) update;
  final Future<void> Function(List<EventAlarm>, List<EventAlarm>) saveDefaults;
  final (List<EventAlarm>, List<EventAlarm>) defaults;
  final Uri? lastCalendar;
  final Future<void> Function(MedicationChange)? saveMedication;
  final Future<void> Function(String)? retryMedication;
  final Future<AsyncCallback?> Function(EventSource, bool)? setDoseTaken;

  List<EventAlarm> alarmsFor(bool allDay) => allDay ? defaults.$2 : defaults.$1;
}

enum SyncStatus { idle, busy, done, error }

typedef _Range = (EventIndex, DateTime, DateTime);

class _Window {
  _Window(Future<({List<CalendarEvent> events, bool truncated})> query) {
    done = query.then<void>(
      (value) {
        result = value;
      },
      onError: (Object _) {
        failed = true;
      },
    );
  }

  late final Future<void> done;
  ({List<CalendarEvent> events, bool truncated})? result;
  var failed = false;
}

Duration _halfHourOf(DateTime time) =>
    Duration(minutes: (time.hour * 60 + time.minute) ~/ 30 * 30);

bool _plainPress(KeyEvent event) {
  final keyboard = HardwareKeyboard.instance;
  return event is! KeyUpEvent &&
      !keyboard.isControlPressed &&
      !keyboard.isAltPressed &&
      !keyboard.isMetaPressed;
}

class _ShortcutsKey extends ShortcutActivator {
  const _ShortcutsKey();

  // GTK reports Shift+/ as a question mark with Shift still held.
  static const _question = CharacterActivator('?', control: true);
  static const _slash = SingleActivator(
    LogicalKeyboardKey.slash,
    control: true,
    shift: true,
  );

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      event is KeyDownEvent &&
      (_question.accepts(event, state) || _slash.accepts(event, state));

  @override
  String debugDescribeKeys() => 'Ctrl+?';
}

class _ZoomKey extends ShortcutActivator {
  const _ZoomKey(this.characters, this.keys);

  static const larger = _ZoomKey(
    ['+', '='],
    [
      LogicalKeyboardKey.add,
      LogicalKeyboardKey.equal,
      LogicalKeyboardKey.numpadAdd,
    ],
  );
  static const smaller = _ZoomKey(
    ['-'],
    [LogicalKeyboardKey.minus, LogicalKeyboardKey.numpadSubtract],
  );
  static const reset = _ZoomKey(
    ['0'],
    [LogicalKeyboardKey.digit0, LogicalKeyboardKey.numpad0],
  );

  final List<String> characters;
  final List<LogicalKeyboardKey> keys;

  // On the Czech layout, the 1 key types "+" and Shift+é types "0".
  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      event is KeyDownEvent &&
      state.isControlPressed &&
      !state.isAltPressed &&
      !state.isMetaPressed &&
      (characters.contains(event.character) ||
          (!state.isShiftPressed && keys.contains(event.logicalKey)));

  @override
  String debugDescribeKeys() => 'Ctrl+${characters.first}';
}

const _headerGap = 12.0;
const _headerLabelPadding = EdgeInsets.symmetric(horizontal: 12);
const _viewKeys = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
];
const _headerMenuStyle = MenuStyle(
  backgroundColor: WidgetStatePropertyAll(Colors.white),
  elevation: WidgetStatePropertyAll(0),
  side: WidgetStatePropertyAll(BorderSide(color: ink)),
  shape: WidgetStatePropertyAll(
    RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(5))),
  ),
);

typedef _HeaderLayout = ({
  double buttonWidth,
  bool useMenu,
  bool titleInRow,
  bool fullTitleFits,
  double controlsWidth,
  bool scrolls,
});

_HeaderLayout _headerLayout({
  required double width,
  required double control,
  required double minimumButton,
  required double todayWidth,
  required double segmentWidth,
  required double fullTitle,
  required double shortTitle,
  required int navigationButtons,
  required bool desktop,
}) {
  const actionButtons = 3;
  final windowButtons = desktop ? 3 : 0;
  final windowGap = desktop ? _headerGap : 0.0;
  final buttonWidth = !desktop
      ? control
      : ((width - todayWidth - 8 - 2 * _headerGap - windowGap) /
                (navigationButtons + actionButtons + windowButtons + 1))
            .clamp(minimumButton, control);
  final fixedWidth =
      (navigationButtons + actionButtons) * buttonWidth +
      todayWidth +
      8 +
      2 * _headerGap;
  final calendarWidth = width - windowGap - windowButtons * buttonWidth;
  final minimumTitle = math.min(fullTitle, shortTitle);
  final centerWidth = calendarWidth - fixedWidth;
  final useMenu =
      centerWidth < segmentWidth ||
      (desktop &&
          centerWidth - segmentWidth - _headerGap < minimumTitle &&
          centerWidth - buttonWidth - _headerGap >= minimumTitle);
  final switcherWidth = useMenu ? buttonWidth : segmentWidth;
  final controlsWidth = fixedWidth + switcherWidth;
  final titleSpace = centerWidth - switcherWidth - _headerGap;
  return (
    buttonWidth: buttonWidth,
    useMenu: useMenu,
    titleInRow: minimumTitle <= titleSpace,
    fullTitleFits: fullTitle <= titleSpace,
    controlsWidth: controlsWidth,
    scrolls: calendarWidth + 0.01 < controlsWidth,
  );
}

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({
    super.key,
    required this.index,
    required this.calendars,
    required this.sync,
    required this.toggleCalendar,
    required this.openAccount,
    this.now = DateTime.now,
    this.status = SyncStatus.idle,
    this.statusDetail,
    this.notice,
    this.editing,
    this.invitations,
    this.importFile,
    this.exportCalendar,
    this.createCalendar,
    this.setCalendarVisibility,
    this.updateCalendar,
    this.setCalendarMarker,
    this.pendingMedicationWrites = const [],
  });

  final EventIndex index;
  final List<CalendarInfo> calendars;
  final VoidCallback sync;
  final void Function(Uri calendar, bool visible) toggleCalendar;
  final VoidCallback openAccount;
  final DateTime Function() now;
  final SyncStatus status;
  final String? statusDetail;
  final String? notice;
  final CalendarEditing? editing;
  final List<PendingMedicationWrite> pendingMedicationWrites;
  final InvitationActions? invitations;
  final Future<int> Function(
    Uri calendar,
    List<IcalComponent> objects,
    ChooseImportCollision choose,
    bool dropParticipants,
  )?
  importFile;
  final Future<CalendarInfo> Function(
    CalendarInfo calendar,
    String name,
    String? color,
  )?
  updateCalendar;
  final Future<CalendarInfo> Function(Uri calendar, String marker)?
  setCalendarMarker;
  final Future<String> Function(Uri calendar)? exportCalendar;
  final Future<CalendarInfo> Function(String name)? createCalendar;
  final Future<void> Function(Uri calendar, bool visible)?
  setCalendarVisibility;

  @override
  CalendarScreenState createState() => CalendarScreenState();
}

class CalendarScreenState extends State<CalendarScreen> {
  late DateTime _selected = _today;
  DateTime? _picked;
  DateTime get _now => widget.index.displayTime(widget.now());
  DateTime get _today => dayOf(_now);
  final _menu = MenuController();
  late var _view =
      CalendarDisplay.of(context)?.preferences.view ?? CalendarView.month;
  bool? _sidebar;
  bool _overlaySidebar = false;
  int _navigation = 0;
  DateTime? _selectedTime;
  final _zoomLevels = <GridZoom, int>{};
  Future<void> _preferenceWrites = Future.value();
  final _agenda = GlobalKey<AgendaViewState>();
  final _month = GlobalKey<MonthViewState>();
  final _week = GlobalKey<WeekViewState>();
  // The month keeps its cursor when the window crosses the docked width.
  final _miniMonth = GlobalKey();
  final _calendarFocus = FocusNode(debugLabel: 'calendar');
  final _eventFocus = FocusNode(debugLabel: 'event');
  final _sidebarFocus = FocusNode(debugLabel: 'sidebar');
  final _miniFocus = FocusNode(debugLabel: 'mini month');
  final _sidebarRows = <Uri, FocusNode>{};
  Uri? _lastSidebarCalendar;
  final _medicationRecoveryFocus = FocusNode();
  EventCursor? _cursor;
  DateTime? _anchor;
  Timer? _clock;
  _Range? _eventRange;
  // Neighbouring periods are queried ahead, so a step paints the e-ink panel once.
  final _windows = <_Range, _Window>{};
  List<CalendarEvent> _visibleEvents = [];
  bool _windowTruncated = false;
  final _createButton = GlobalKey();
  final _pendingChanges = <_PendingChange>[];
  static const _undoDuration = Duration(seconds: 6);
  ({AsyncCallback change, bool taken, int order, String title, DateTime time})?
  _doseUndo;
  Timer? _doseUndoTimer;
  var _undoOrder = 0;
  var _doseWriting = false;
  final _commits = <Future<bool>>{};
  String? _operationError;
  String? _retryingMedication;

  List<CalendarInfo> get _writable => [
    for (final calendar in widget.calendars)
      if (calendar.writable) calendar,
  ];

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_whileCovered);
    _clock = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_whileCovered);
    _calendarFocus.dispose();
    _eventFocus.dispose();
    _sidebarFocus.dispose();
    _miniFocus.dispose();
    for (final node in _sidebarRows.values) {
      node.dispose();
    }
    _medicationRecoveryFocus.dispose();
    _clock?.cancel();
    _doseUndoTimer?.cancel();
    for (final pending in _pendingChanges) {
      pending.timer.cancel();
    }
    super.dispose();
  }

  void _select(
    DateTime date, {
    DateTime? time,
    bool pick = false,
    DateTime? anchor,
  }) {
    setState(() {
      _selected = date;
      _selectedTime = time;
      if (pick) _picked = date;
      _anchor = anchor;
      _cursor = null;
      _navigation++;
    });
    // A picked day takes the keyboard back from a focused button, so Enter creates on it.
    _syncFocus(calendar: pick);
  }

  // The week marks a picked day only by its half hour, the one Enter creates at.
  void _pick(DateTime date) => _select(
    date,
    time: _view == CalendarView.week ? _slotOn(date) : null,
    pick: true,
  );

  void _goToToday() => _select(_today);

  DateTime get _slot => _slotOn(_selected);

  DateTime _slotOn(DateTime day) {
    if (_selectedTime case final time? when dayOf(time) == day) {
      return day.add(_halfHourOf(time));
    }
    return day.add(
      day == _today ? _halfHourOf(_now) : const Duration(hours: 9),
    );
  }

  DateTime get _rangeEnd => _view == CalendarView.week ? _slot : _selected;

  (DateTime, DateTime)? get _range {
    if (_picked != _selected || _cursor != null) return null;
    final anchor = _anchor;
    if (_view == CalendarView.month) {
      return anchor == null ? null : (anchor, _selected);
    }
    if (_view != CalendarView.week || _selectedTime == null) return null;
    final slot = _slot;
    final first = anchor == null || slot.isBefore(anchor) ? slot : anchor;
    final last = anchor == null || anchor.isBefore(slot) ? slot : anchor;
    return (first, last.add(const Duration(minutes: 30)));
  }

  void _stepSlot(int slots, {bool extend = false}) {
    final slot = _slot;
    final next = slot.add(Duration(minutes: 30 * slots));
    _select(
      _selected,
      time: dayOf(next) == _selected ? next : slot,
      pick: true,
      anchor: extend ? _anchor ?? slot : null,
    );
  }

  int _zoomLevel(GridZoom grid) =>
      _zoomLevels[grid] ??
      CalendarDisplay.of(context)?.preferences.zoom(grid) ??
      grid.initial;

  bool _changeZoom(int? delta) {
    final grid = _view.zoom;
    if (grid == null) return false;
    final current = _zoomLevel(grid);
    final next = delta == null
        ? grid.initial
        : (current + delta).clamp(grid.min, grid.max);
    if (next == current) return false;
    setState(() => _zoomLevels[grid] = next);
    _savePreferences({grid.key: '$next'});
    return true;
  }

  void _savePreferences(Map<String, String> changes) {
    final save = CalendarDisplay.of(context)?.save;
    if (save == null) return;
    _preferenceWrites = _preferenceWrites.then((_) async {
      try {
        await save(changes);
      } on Exception {
        if (mounted) {
          setState(() => _operationError = Dates(context).l10n.storageError);
        }
      }
    });
  }

  void _toggleAgenda() {
    final collapsed =
        CalendarDisplay.of(context)?.preferences.agendaCollapsed ?? false;
    _savePreferences({'agendaCollapsed': '${!collapsed}'});
  }

  void _setView(CalendarView view) {
    setState(() {
      _view = view;
      _cursor = null;
      _anchor = null;
    });
    _syncFocus();
    _savePreferences({'view': view.name});
  }

  bool _sidebarFits(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= scaledExtent(context, 820);

  // Only the docked sidebar is saved, so a narrow window never starts with the calendar covered.
  bool _sidebarOpen(BuildContext context) => _sidebarFits(context)
      ? _sidebar ?? CalendarDisplay.of(context)?.preferences.sidebar ?? true
      : _overlaySidebar;

  void _toggleSidebar() => _sidebarFocus.hasFocus
      ? _leaveSidebar(hide: true)
      : _setSidebarOpen(!_sidebarOpen(context));

  void _setSidebarOpen(bool open) {
    if (!_sidebarFits(context)) {
      setState(() => _overlaySidebar = open);
      return;
    }
    setState(() => _sidebar = open);
    _savePreferences({'sidebar': '$open'});
  }

  Iterable<CalendarInfo> get _sidebarCalendars =>
      widget.calendars.where((calendar) => calendar.available);

  FocusNode _sidebarRow(Uri href) => _sidebarRows.putIfAbsent(
    href,
    () => FocusNode(debugLabel: 'sidebar calendar'),
  );

  void _sidebarRowFocused(Uri href) {
    _lastSidebarCalendar = href;
    if (_sidebarRows[href]?.context case final row?) revealFocus(row);
  }

  void _focusOrHideSidebar() {
    if (_sidebarFocus.hasFocus) {
      _leaveSidebar(hide: true);
      return;
    }
    if (!_sidebarOpen(context)) _setSidebarOpen(true);
    _miniFocus.requestFocus();
  }

  void _leaveSidebar({bool hide = false}) {
    _syncFocus(calendar: true);
    if (hide || !_sidebarFits(context)) _setSidebarOpen(false);
  }

  void _pickFromSidebar(DateTime day) {
    _pick(day);
    _leaveSidebar();
  }

  KeyEventResult _onSidebarKey(FocusNode _, KeyEvent event) {
    if (!_plainPress(event)) return KeyEventResult.ignored;
    final press = event is KeyDownEvent;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (press) _leaveSidebar();
      return KeyEventResult.handled;
    }
    final calendars = _sidebarCalendars.toList();
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      if (!press) return KeyEventResult.handled;
      final row = _miniFocus.hasPrimaryFocus
          ? preferredCalendar(calendars, _lastSidebarCalendar)
          : null;
      (row == null ? _miniFocus : _sidebarRow(row.href)).requestFocus();
      return KeyEventResult.handled;
    }
    final index = calendars.indexWhere(
      (calendar) => _sidebarRows[calendar.href]?.hasPrimaryFocus ?? false,
    );
    // The month and its chevrons keep their own keys.
    if (index < 0) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.home:
      case LogicalKeyboardKey.end:
        final next = switch (event.logicalKey) {
          LogicalKeyboardKey.home => 0,
          LogicalKeyboardKey.end => calendars.length - 1,
          LogicalKeyboardKey.arrowUp => index - 1,
          _ => index + 1,
        }.clamp(0, calendars.length - 1);
        if (next != index) _sidebarRow(calendars[next].href).requestFocus();
      // The row's button toggles itself, once per press.
      case LogicalKeyboardKey.space:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        if (press) return KeyEventResult.ignored;
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowRight:
        break;
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _toggleMenu() => _menu.isOpen ? _menu.close() : _menu.open();

  void _stepView(int offset) => _setView(
    CalendarView.values[(_view.index + offset) % CalendarView.values.length],
  );

  void _stepPeriod(int offset) {
    if (_view == CalendarView.month) {
      _select(shiftMonths(_selected, offset));
    } else if (_view == CalendarView.agenda && _agenda.currentState != null) {
      _agenda.currentState!.stepWeek(offset);
    } else {
      _select(shiftDays(_selected, offset * 7));
    }
  }

  void _stepDay(int offset, {bool extend = false}) {
    final anchor = extend ? _anchor ?? _rangeEnd : null;
    switch (_view) {
      case CalendarView.month:
        _select(shiftDays(_selected, offset), pick: true, anchor: anchor);
      case CalendarView.week:
        _select(
          shiftDays(_selected, offset),
          time: _slot.add(Duration(days: offset)),
          pick: true,
          anchor: anchor,
        );
      case CalendarView.agenda:
    }
  }

  List<EventCursor> get _stops =>
      switch (_view) {
        CalendarView.month => _month.currentState?.stops,
        CalendarView.week => _week.currentState?.stops,
        CalendarView.agenda => _agenda.currentState?.stops,
      } ??
      const [];

  List<CalendarEvent> get _displayed => _pendingChanges.isEmpty
      ? _visibleEvents
      : _visibleEvents
            .where(
              (event) => !_pendingChanges.any(
                (pending) => pending.patch == null && pending.covers(event),
              ),
            )
            .toList();

  CalendarEvent? _eventAt(EventCursor? cursor) => cursor == null
      ? null
      : _displayed.where((event) => eventKey(event) == cursor.key).firstOrNull;

  bool _moveCursor(int delta) {
    final stops = _stops;
    final onEvent = _eventFocus.hasPrimaryFocus;
    if (stops.isEmpty) {
      if (onEvent) _leaveEvent();
      return onEvent;
    }
    final cursor = _cursor;
    var index = onEvent && cursor != null ? stops.indexOf(cursor) : -1;
    if (index >= 0) {
      index = (index + delta) % stops.length;
    } else {
      final from = onEvent ? cursor?.day ?? _selected : _selected;
      index = delta > 0
          ? stops.indexWhere((stop) => !stop.day.isBefore(from))
          : stops.lastIndexWhere((stop) => stop.day.isBefore(from));
      if (index < 0) index = delta > 0 ? 0 : stops.length - 1;
    }
    _focusStop(stops[index]);
    return true;
  }

  void _focusStop(EventCursor stop) {
    final event = _eventAt(stop);
    setState(() {
      _cursor = stop;
      _anchor = null;
      // The agenda lists weeks from the selected day, so it keeps that day while the cursor moves.
      if (_view != CalendarView.agenda) {
        _selected = stop.day;
        _picked = stop.day;
      }
      if (_view == CalendarView.week) _selectedTime = _slotOf(stop, event);
    });
    _syncFocus();
  }

  // The week slot follows the event, so the arrows go on from its start.
  DateTime _slotOf(EventCursor stop, CalendarEvent? event) {
    final from = event == null || event.allDay ? _slot : event.start;
    if (dayOf(from) != stop.day && from != _slot) return stop.day;
    return stop.day.add(_halfHourOf(from));
  }

  void _leaveEvent() {
    setState(() => _cursor = null);
    _syncFocus(calendar: ModalRoute.of(context)?.isCurrent ?? true);
  }

  // The views give one focus node to the cursor's chip, so focus follows the cursor a frame later.
  void _syncFocus({bool calendar = false}) {
    final cursor = _cursor;
    // A button that hands the node on keeps its focus ring, so the focus leaves it first.
    if (calendar || cursor != null || _eventFocus.hasFocus) {
      _calendarFocus.requestFocus();
    }
    if (cursor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _cursor != cursor) return;
      if (_focusChip() case final chip?) {
        if (chip.mounted) revealFocus(chip);
      } else {
        _leaveEvent();
      }
    });
  }

  BuildContext? _focusChip() {
    final chip = _eventFocus.parent == null ? null : _eventFocus.context;
    if (chip != null) _eventFocus.requestFocus();
    return chip;
  }

  // A dialog or page pushed above takes the focus only in its first frame.
  KeyEventResult _whileCovered(KeyEvent _) =>
      _calendarFocus.hasFocus && ModalRoute.isCurrentOf(context) == false
      ? KeyEventResult.handled
      : KeyEventResult.ignored;

  // A focused button keeps Enter for itself, so the calendar only takes it when it has the focus.
  KeyEventResult _onCalendarKey(FocusNode node, KeyEvent event) {
    final onDay = node.hasPrimaryFocus;
    final onEvent = _eventFocus.hasPrimaryFocus;
    if (!_plainPress(event) || !onDay && !onEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.tab) {
      return _moveCursor(HardwareKeyboard.instance.isShiftPressed ? -1 : 1)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape && (onEvent || _anchor != null)) {
      if (onEvent) {
        _leaveEvent();
      } else {
        setState(() => _anchor = null);
      }
      return KeyEventResult.handled;
    }
    if (onEvent && key == LogicalKeyboardKey.delete) {
      if (_eventAt(_cursor) case final focused?) unawaited(_delete(focused));
      return KeyEventResult.handled;
    }
    if (!onDay ||
        (key != LogicalKeyboardKey.enter &&
            key != LogicalKeyboardKey.numpadEnter) ||
        widget.editing == null ||
        _writable.isEmpty) {
      return KeyEventResult.ignored;
    }
    switch (_view) {
      case CalendarView.month:
        unawaited(_createOnSelected());
      case CalendarView.week:
        unawaited(_createOnSlot());
      case CalendarView.agenda:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _createOnSelected() async {
    final day = _selected;
    final end = _anchor ?? day;
    _select(day, pick: true, anchor: _anchor);
    // Picking may scroll the grid in a post-frame callback, so the cell settles one frame later.
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && _selected == day) _month.currentState?.createOn(day, end);
  }

  Future<void> _createOnSlot() async {
    final slot = _slot;
    _select(_selected, time: slot, pick: true, anchor: _anchor);
    final (start, end) = _range!;
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && _selectedTime == slot) {
      _week.currentState?.createAt(start, end);
    }
  }

  void _undoLast() {
    final pending = _pendingChanges
        .where((change) => !change.saving)
        .lastOrNull;
    final dose = _doseUndo;
    if (dose != null && (pending == null || dose.order > pending.order)) {
      unawaited(_undoDose());
    } else if (pending != null) {
      _undo(pending);
    }
  }

  Future<void> _recordDose(CalendarEvent event, bool taken) async {
    if (_doseWriting) return;
    final order = ++_undoOrder;
    await _runDoseWrite(() async {
      final change = await widget.editing!.setDoseTaken!(event.source!, taken);
      if (mounted && change != null) {
        final zone = MedicationState.read(event.source!.master)!.plan.zone;
        _doseUndoTimer?.cancel();
        setState(() {
          _doseUndo = (
            change: change,
            taken: taken,
            order: order,
            title: plainDoseTitle(event.title),
            time: wallIn(event.start, zone),
          );
        });
        _doseUndoTimer = Timer(_undoDuration, () => setState(_dropDoseUndo));
      }
    });
  }

  void _dropDoseUndo() {
    _doseUndoTimer?.cancel();
    _doseUndo = null;
  }

  Future<void> _undoDose() async {
    final dose = _doseUndo;
    if (_doseWriting || dose == null) return;
    await _runDoseWrite(() async {
      await dose.change();
      if (mounted) setState(_dropDoseUndo);
    });
  }

  Future<void> _runDoseWrite(Future<void> Function() write) async {
    setState(() {
      _doseWriting = true;
      _operationError = null;
    });
    try {
      await write();
    } catch (error) {
      if (mounted) {
        final uncertain = needsSync(error);
        setState(() {
          if (uncertain) _dropDoseUndo();
          final l = Dates(context).l10n;
          _operationError = uncertain
              ? l.writeNeedsSync
              : eventWriteError(l, error);
        });
        if (uncertain || error is ResourceConflict || error is EventMissing) {
          widget.sync();
        }
      }
    } finally {
      if (mounted) setState(() => _doseWriting = false);
    }
  }

  // Only the keyboard moves the focus into an event, so a click leaves the popover unfocused.
  static bool _focusedWithin(BuildContext anchor) {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null || !anchor.mounted) return false;
    var within = focused == anchor;
    if (!within) {
      focused.visitAncestorElements((element) {
        within = element == anchor;
        return !within;
      });
    }
    return within;
  }

  Future<void> _openEvent(
    BuildContext anchor,
    CalendarEvent event, {
    bool? keyboard,
    Offset? location,
  }) {
    final actions = widget.invitations;
    final invitation =
        actions == null || event.cancelled || event.kind == EventKind.medication
        ? null
        : MeetingInvitation.fromEvent(
            event,
            actions.addresses,
            local: widget.index.zone,
          );
    if (invitation == null) {
      return calendarPopover<void>(
        anchor,
        EventDetails(
          event,
          _today,
          onEdit: widget.editing == null ? null : _edit,
          onExport: widget.exportCalendar == null ? null : _exportEvent,
          onDelete: widget.editing == null
              ? null
              : (event) => unawaited(_delete(event)),
          keyboard: keyboard ?? _focusedWithin(anchor),
          medication: _medicationDetails(event),
          medicationNow: widget.now(),
          onDoseTaken: widget.editing?.setDoseTaken == null || _doseWriting
              ? null
              : (taken) => unawaited(_recordDose(event, taken)),
        ),
        location: location,
        width: event.kind == EventKind.medication
            ? scaledExtent(context, 380)
            : 380,
      );
    }
    return _openInvitation(
      invitation,
      anchor: anchor,
      event: event,
      location: location,
    );
  }

  Future<void> _openInvitation(
    MeetingInvitation message, {
    BuildContext? anchor,
    CalendarEvent? event,
    Offset? location,
  }) async {
    final lookup = widget.invitations?.find;
    if (lookup == null) return;
    final existing = message.source?.resource ?? await lookup(message);
    if (!mounted || anchor != null && !anchor.mounted) return;
    final actions = widget.invitations!;
    final view = InvitationDialog(
      message: message,
      existing: existing,
      occurrence: event,
      calendars: [
        for (final calendar in widget.calendars)
          if (existing == null
              ? calendar.writable
              : calendar.href == existing.calendar)
            calendar,
      ],
      zone: widget.index.zone,
      actions: actions,
      popover: anchor != null,
      onEdit: event == null || event.calendar.readOnly || widget.editing == null
          ? null
          : () => _edit(event),
      onExport: event == null || widget.exportCalendar == null
          ? null
          : () => _exportEvent(event),
      selected: widget.editing?.lastCalendar,
    );
    final result = anchor == null
        ? await editDialog<InvitationWrite>(context, view)
        : await calendarPopover<InvitationWrite>(
            anchor,
            view,
            width: 550,
            location: location,
          );
    if (!mounted || result == null) return;
    await _offerReply(message, actions, result);
  }

  Future<void> _offerReply(
    MeetingInvitation message,
    InvitationActions actions,
    InvitationWrite result,
  ) async {
    final l = Dates(context).l10n;
    if (result.serverScheduled || result.reply == null) {
      await _messageDialog(
        l.meetingInvitation,
        Text(result.serverScheduled ? l.replyServerHandled : l.invitationSaved),
      );
      return;
    }
    final delivery =
        CalendarDisplay.of(context)?.preferences.replyDelivery ??
        ReplyDelivery.ask;
    final title =
        message.event.property('SUMMARY')?.text ?? l.meetingInvitation;
    final reply = await editDialog<ReplyOutcome>(
      context,
      ReplyDialog(
        recipient: message.recipient!,
        initial: delivery,
        serverFailure: result.serverFailure,
        run: (method) => actions.deliver(
          method,
          message.recipient!,
          '${l.invitationReply} · $title',
          l.meetingInvitation,
          result.reply!,
        ),
      ),
    );
    if (!mounted) return;
    await _messageDialog(
      l.invitationReply,
      Text(switch (reply) {
        ReplyOutcome.sent => l.replySent,
        ReplyOutcome.composed => l.replyComposed,
        ReplyOutcome.saved => l.replySaved,
        ReplyOutcome.uncertain => l.replyUncertain,
        _ => l.replyNotSent,
      }),
    );
  }

  Future<void>? _fileAction;

  Future<void> importCalendar([String? dropped]) async {
    if (dropped == null && _fileAction != null) return;
    while (_fileAction != null) {
      await _fileAction;
      if (!mounted) return;
    }
    final run = _importCalendar(dropped);
    _fileAction = run;
    try {
      await run;
    } finally {
      if (identical(_fileAction, run)) _fileAction = null;
    }
  }

  Future<void> _importCalendar(String? dropped) async {
    final save = widget.importFile;
    if (save == null) return;
    final l = Dates(context).l10n;
    try {
      final filename = dropped ?? await chooseCalendarFile();
      if (filename == null || !mounted) return;
      final (:invitations, calendars: objects) = await readCalendarFile(
        filename,
      );
      if (!mounted) return;
      if (invitations.isNotEmpty) {
        for (final invitation in invitations) {
          if (!mounted) return;
          await _openInvitation(invitation);
        }
        return;
      }
      final calendars = _writable;
      if (calendars.isEmpty) {
        await _messageDialog(l.importCalendarFile, Text(l.noWritableCalendar));
        return;
      }
      final count = await editDialog<int>(
        context,
        CalendarFileDialog(
          title: l.importCalendarFile,
          action: l.importAction,
          calendars: calendars,
          selected: widget.editing?.lastCalendar,
          filename: path.basename(filename),
          run: (calendar) => save(calendar.href, objects, _chooseImport, false),
          withParticipants: importHasParticipants(objects)
              ? (calendar, drop) =>
                    save(calendar.href, objects, _chooseImport, drop)
              : null,
        ),
      );
      if (mounted && count != null) {
        await _messageDialog(
          l.importCalendarFile,
          Text(l.importCompleted(count)),
        );
      }
    } on FormatException {
      if (mounted) {
        await _messageDialog(l.importCalendarFile, Text(l.invalidCalendarFile));
      }
    } catch (error) {
      if (mounted) {
        await _messageDialog(
          l.importCalendarFile,
          Text(eventWriteError(l, error)),
        );
      }
    }
  }

  Future<ImportChoice> _chooseImport(ImportCollision conflict) async {
    if (!mounted) return ImportChoice.skip;
    final l = Dates(context).l10n;
    return await editDialog<ImportChoice>(
          context,
          _EditChoices(
            title: '${l.importDuplicate} · ${conflict.title ?? conflict.uid}',
            choices: [
              if (conflict.canUpdate) (l.importUpdate, ImportChoice.update),
              (l.importKeepBoth, ImportChoice.keepBoth),
              (l.importSkip, ImportChoice.skip),
            ],
            cancel: false,
          ),
        ) ??
        ImportChoice.skip;
  }

  Future<bool?> _saveFile(String title, List<int> bytes) async {
    final name = title.replaceAll(RegExp(r'[/\\\x00-\x1f]'), '_').trim();
    final target = await chooseCalendarFile(
      exportName: '${name.isEmpty ? 'calendar' : name}.ics',
    );
    if (target == null) return null;
    await writeCalendarFile(target, bytes);
    return true;
  }

  Future<void> _exportEvent(CalendarEvent event) async {
    final l = Dates(context).l10n;
    try {
      await _saveFile(eventTitle(event, l), event.source!.resource.bytes);
    } on Exception {
      if (mounted) _dialog(l.exportEventFile, Text(l.storageError));
    }
  }

  Future<void> _exportCalendar() async {
    final l = Dates(context).l10n;
    if (widget.calendars.isEmpty) {
      _dialog(l.exportCalendarFile, Text(l.noCalendars));
      return;
    }
    await editDialog<bool>(
      context,
      CalendarFileDialog(
        title: l.exportCalendarFile,
        action: l.exportAction,
        calendars: widget.calendars,
        selected: widget.editing?.lastCalendar,
        run: (calendar) async {
          final data = await widget.exportCalendar!(calendar.href);
          return _saveFile(calendar.name, encodeIcalendar(data));
        },
      ),
    );
  }

  void _manageCalendars() => unawaited(
    editDialog<void>(
      context,
      CalendarManagement(
        calendars: widget.calendars,
        create: widget.createCalendar!,
        setVisible: widget.setCalendarVisibility!,
        update: widget.updateCalendar,
        setMarker: widget.setCalendarMarker,
      ),
    ),
  );

  void _createToday() {
    final anchor = _createButton.currentContext;
    if (anchor == null) return;
    final start = _today.add(_halfHourOf(_now));
    unawaited(
      _quickAdd(
        anchor,
        EventTimes(
          start,
          start.add(const Duration(minutes: 30)),
          allDay: false,
        ),
      ),
    );
  }

  void _createOnGrid(
    BuildContext anchor,
    EventTimes times,
    Offset location, {
    double anchorHeight = 0,
  }) => unawaited(_quickAdd(anchor, times, location, anchorHeight));

  Future<void> _quickAdd(
    BuildContext anchor,
    EventTimes selected, [
    Offset? location,
    double? anchorHeight,
  ]) async {
    final editing = widget.editing!;
    final l = Dates(context).l10n;
    final calendars = _writable;
    if (calendars.isEmpty) {
      _dialog(l.newEvent, Text(l.noWritableCalendar));
      return;
    }
    final calendar = preferredCalendar(calendars, editing.lastCalendar)!;
    final times = EventTimes(
      selected.start,
      selected.end,
      allDay: selected.allDay,
      tzid: selected.allDay ? null : widget.index.zone.name,
    );
    final initial = EventDraft(calendar: calendar.href, times: times);
    final caption = Dates(context).range(
      CalendarEvent(
        calendar: calendar,
        start: times.start,
        end: times.end,
        allDay: times.allDay,
        title: '',
      ),
      _today,
    );
    final draft = await calendarPopover<EventDraft>(
      anchor,
      QuickAdd(
        draft: initial,
        calendars: calendars,
        caption: caption,
        defaultAlarms: editing.alarmsFor(times.allDay),
        save: editing.create,
      ),
      width: 410,
      location: location,
      anchorHeight: anchorHeight,
    );
    if (!mounted || draft == null) return;
    await editDialog<void>(
      context,
      EventEditor(
        initial: draft,
        calendars: calendars,
        zone: widget.index.zone,
        alarmsFor: editing.alarmsFor,
        medicationNow: widget.now(),
        retryMedication: _editorMedicationRetry(editing),
        saveMedication: editing.saveMedication == null
            ? null
            : (change) async {
                await editing.saveMedication!(change);
                return true;
              },
        save: (draft) async {
          await editing.create(draft);
          return true;
        },
      ),
    );
  }

  void _edit(CalendarEvent event) {
    final source = event.source;
    final editing = widget.editing;
    if (event.calendar.readOnly || source == null || editing == null) return;
    if (event.kind == EventKind.medication &&
        _editMedication(event, source, editing)) {
      return;
    }
    final initial = EventDraft.forEvent(
      event,
      widget.index.zone,
      kind: event.kind == EventKind.medication ? EventKind.event : null,
    );
    unawaited(
      editDialog<void>(
        context,
        EventEditor(
          initial: initial,
          calendars: _writable,
          zone: widget.index.zone,
          participants: source.hasParticipants,
          save: (draft) async {
            var patch = EventPatch(initial, draft);
            if (!patch.hasChanges) return true;
            final scope = await _editScope(source, patch: patch);
            if (scope == null || !mounted) return false;
            while (true) {
              try {
                await _update(editing, source, patch, scope);
                return true;
              } on DetachedOccurrences catch (detached) {
                if (!mounted) return false;
                final l = Dates(context).l10n;
                final remove = await editDialog<bool>(
                  context,
                  _EditChoices<bool>(
                    title: l.detachedOccurrences(detached.count),
                    choices: [(l.removeAndSave, true)],
                  ),
                );
                if (remove != true || !mounted) return false;
                patch = EventPatch(
                  initial,
                  draft,
                  dropDetached: detached.occurrences,
                );
              }
            }
          },
          delete: () => _delete(event),
        ),
      ),
    );
  }

  MedicationState? _medicationDetails(CalendarEvent event) {
    final master = event.source?.master;
    if (master == null || event.kind != EventKind.medication) return null;
    final id = medicationIdOf(master);
    try {
      if (id != null) {
        return MedicationHistory.find(widget.index.snapshot, id)?.state ??
            MedicationState.read(master);
      }
    } on Exception {
      return MedicationState.read(master);
    }
    return null;
  }

  bool _editMedication(
    CalendarEvent event,
    EventSource source,
    CalendarEditing editing,
  ) {
    final save = editing.saveMedication;
    if (save == null) return false;
    final id = medicationIdOf(source.master)!;
    if (_medicationRetryPending(id)) {
      setState(
        () => _operationError = Dates(context).l10n.medicationWritePending,
      );
      return true;
    }
    if (_pendingChanges.any((pending) => pending.medication?.state.id == id)) {
      return true;
    }
    try {
      final history = MedicationHistory.find(widget.index.snapshot, id);
      if (history == null) return false;
      _editMedicationHistory(history, editing, event: event);
      return true;
    } on UnsupportedEventEdit {
      return false;
    } on Exception catch (error) {
      setState(
        () => _operationError = eventWriteError(Dates(context).l10n, error),
      );
      return true;
    }
  }

  bool _medicationRetryPending(String id) => widget.pendingMedicationWrites.any(
    (pending) => pending.id == id && !pending.needsRepair,
  );

  void _editMedicationHistory(
    MedicationHistory history,
    CalendarEditing editing, {
    CalendarEvent? event,
  }) {
    final plan = history.state.plan;
    final first = history.records.firstOrNull;
    final source =
        event?.source ??
        (first == null
            ? null
            : EventSource(
                first.resource,
                first.master,
                first.master,
                DateTime.utc(1),
              ));
    unawaited(
      editDialog<void>(
        context,
        EventEditor(
          initial: event != null
              ? EventDraft.forEvent(event, widget.index.zone)
              : EventDraft(
                  calendar: history.calendar,
                  times: EventTimes(
                    plan.start,
                    plan.start.add(const Duration(minutes: 30)),
                    allDay: false,
                    tzid: plan.zone.name,
                  ),
                  title: plan.name,
                  kind: EventKind.medication,
                ),
          calendars: _writable,
          zone: widget.index.zone,
          medicationHistory: history,
          medicationNow: widget.now(),
          retryMedication: _editorMedicationRetry(editing),
          save: (_) => throw const UnsupportedEventEdit(),
          saveMedication: (change) async {
            await editing.saveMedication!(change);
            return true;
          },
          endMedication: source == null
              ? null
              : (change) async {
                  _stageChange(
                    _PendingChange(
                      source,
                      EditScope.all,
                      editing,
                      medication: change,
                    ),
                  );
                  if (event != null && _cursor?.key == eventKey(event)) {
                    _leaveEvent();
                  }
                  return true;
                },
        ),
      ),
    );
  }

  void _openMedicationRepair(PendingMedicationWrite pending) {
    try {
      final editing = widget.editing!;
      final history = MedicationHistory.find(widget.index.snapshot, pending.id);
      if (history == null || editing.saveMedication == null) {
        throw const UnsupportedEventEdit();
      }
      _editMedicationHistory(history, editing);
    } on Exception catch (error) {
      setState(
        () => _operationError = eventWriteError(Dates(context).l10n, error),
      );
    }
  }

  Future<void> Function(String)? _editorMedicationRetry(
    CalendarEditing editing,
  ) {
    final retry = editing.retryMedication;
    if (retry == null) return null;
    return (id) async {
      try {
        await retry(id);
      } on MedicationRepairRequired catch (error) {
        if (mounted) {
          setState(
            () => _operationError = eventWriteError(Dates(context).l10n, error),
          );
        }
        rethrow;
      }
    };
  }

  Future<void> _retryMedication(String id) async {
    setState(() {
      _retryingMedication = id;
      _operationError = null;
    });
    try {
      await widget.editing!.retryMedication!(id);
    } on Exception catch (error) {
      if (mounted) {
        setState(
          () => _operationError = eventWriteError(Dates(context).l10n, error),
        );
      }
    } finally {
      if (mounted) setState(() => _retryingMedication = null);
    }
  }

  Widget _medicationRecoveryButton(
    Dates dates,
    PendingMedicationWrite pending,
    int index,
  ) {
    final repair = pending.needsRepair;
    final label = repair
        ? dates.l10n.medicationRepairPlan(pending.name)
        : dates.l10n.medicationRetryPlan(pending.name);
    return calendarTooltip(
      withKeys(label, index == 0 ? 'Alt+P, Enter' : 'Tab, Enter'),
      control: true,
      child: OutlinedButton(
        focusNode: index == 0 ? _medicationRecoveryFocus : null,
        onPressed: _retryingMedication != null
            ? null
            : repair
            ? () => _openMedicationRepair(pending)
            : () => unawaited(_retryMedication(pending.id)),
        child: Text(label),
      ),
    );
  }

  Future<bool> _delete(CalendarEvent event) async {
    final source = event.source;
    final editing = widget.editing;
    if (source == null || editing == null || !event.editable) return false;
    if (event.kind == EventKind.medication) {
      return _deleteMedication(event, source, editing);
    }
    final scope = await _editScope(source, deleting: true);
    if (scope == null || !mounted) return false;
    final bool staged;
    try {
      staged = await _stageEventDeletion(event, source, scope, editing);
    } on Exception catch (error) {
      if (mounted) {
        setState(
          () => _operationError = eventWriteError(Dates(context).l10n, error),
        );
      }
      return false;
    }
    if (staged && mounted && _cursor?.key == eventKey(event)) _leaveEvent();
    return staged;
  }

  Future<bool> _deleteMedication(
    CalendarEvent event,
    EventSource source,
    CalendarEditing editing,
  ) async {
    final l = Dates(context).l10n;
    try {
      final id = medicationIdOf(source.master)!;
      final history = editing.saveMedication == null
          ? null
          : MedicationHistory.find(widget.index.snapshot, id);
      final records = history?.doseRecordCount ?? 0;
      final deletePlan = records == 0
          ? l.medicationDeletePlan
          : '${l.medicationDeletePlan}\n${l.medicationDeleteRecords(records)}';
      final choice = await editDialog<int>(
        context,
        _EditChoices<int>(
          title: l.medicationDeleteTitle,
          choices: [
            (l.medicationDeleteDose, 0),
            if (editing.saveMedication != null) ...[
              (l.medicationEndFromDose, 1),
              (deletePlan, 2),
            ],
          ],
        ),
      );
      if (choice == null || !mounted) return false;
      if (choice == 0) {
        await _stageEventDeletion(
          event,
          source,
          source.recurring ? EditScope.only : EditScope.all,
          editing,
        );
      } else {
        if (_pendingChanges.any(
              (pending) => pending.medication?.state.id == id,
            ) ||
            _medicationRetryPending(id)) {
          throw const MedicationWritePending();
        }
        final plan = choice == 2
            ? history
            : MedicationHistory.find(widget.index.snapshot, id);
        if (plan == null) throw const UnsupportedEventEdit();
        _stageChange(
          _PendingChange(
            source,
            EditScope.all,
            editing,
            medication: MedicationChange.end(
              plan,
              event.start,
              deleteWhole: choice == 2,
            ),
          ),
        );
      }
      if (mounted && _cursor?.key == eventKey(event)) _leaveEvent();
      return true;
    } on Exception catch (error) {
      if (mounted) setState(() => _operationError = eventWriteError(l, error));
      return false;
    }
  }

  void _move(CalendarEvent event, DateTime when, {required bool dateOnly}) {
    final source = event.source;
    final editing = widget.editing;
    if (source == null ||
        editing == null ||
        !event.editable ||
        source.master.property(medicationDoseProperty)?.text ==
            medicationCallMarker) {
      return;
    }
    final systemZone = widget.index.zone;
    final draft = EventDraft.forEvent(event, systemZone);
    final original = draft.times;
    DateTime start;
    if (event.allDay) {
      start = dayOf(when);
    } else {
      final display = wallClock(event.start);
      final target = dateOnly
          ? DateTime.utc(
              when.year,
              when.month,
              when.day,
              display.hour,
              display.minute,
              display.second,
            )
          : when;
      final instant = IcalDate(
        target,
        systemZone,
        allDay: false,
      ).instant(omitGap: true);
      if (instant == null) {
        setState(() => _operationError = Dates(context).l10n.invalidSchedule);
        return;
      }
      final zone = original.location(systemZone);
      if (zone == null) {
        setState(() => _operationError = Dates(context).l10n.unsupportedEdit);
        return;
      }
      start = wallIn(instant, zone);
    }
    final shift = start.difference(original.start);
    if (shift == Duration.zero) return;
    final patch = EventPatch(
      draft,
      draft.withTimes(
        EventTimes(
          start,
          original.end.add(shift),
          allDay: original.allDay,
          tzid: original.tzid,
          utc: original.utc,
          zones: original.zones,
        ),
      ),
    );
    unawaited(_saveMove(source, patch, editing));
  }

  Future<void> _saveMove(
    EventSource source,
    EventPatch patch,
    CalendarEditing editing,
  ) async {
    final scope = patch.before.kind == EventKind.medication
        ? (source.recurring ? EditScope.only : EditScope.all)
        : await _editScope(source, patch: patch);
    if (scope == null || !mounted) return;
    if (patch.before.kind == EventKind.medication) {
      try {
        EventResource(
          source.resource,
          source,
          widget.index.zone,
        ).checkMedicationMove(patch, widget.now());
      } catch (error) {
        setState(
          () => _operationError = eventWriteError(Dates(context).l10n, error),
        );
        return;
      }
    }
    if (source.hasParticipants) {
      final l = Dates(context).l10n;
      final confirm = await editDialog<bool>(
        context,
        _EditChoices<bool>(
          title: l.moveMeetingConfirm,
          choices: [(l.moveEvent, true)],
        ),
      );
      if (confirm != true || !mounted) return;
    }
    _stageChange(_PendingChange(source, scope, editing, patch: patch));
  }

  Future<bool> _stageEventDeletion(
    CalendarEvent event,
    EventSource source,
    EditScope scope,
    CalendarEditing editing,
  ) async {
    final actions = widget.invitations;
    final decline = declineOnDeletion(
      event,
      scope,
      actions?.addresses ?? const {},
      widget.index.zone,
    );
    if (actions == null || decline == null) {
      _stageChange(_PendingChange(source, scope, editing));
      return true;
    }
    final (:message, :attendee) = decline;
    final l = Dates(context).l10n;
    final send = await editDialog<bool>(
      context,
      _EditChoices<bool>(
        title: l.deleteAcceptedMeeting,
        choices: [(l.sendDecline, true), (l.deleteWithoutReply, false)],
      ),
    );
    if (send == null || !mounted) return false;
    _stageChange(
      _PendingChange(
        source,
        scope,
        editing,
        decline: send
            ? () async {
                final result = await actions.respond(
                  message,
                  InvitationAction.decline,
                  attendee,
                  source.resource.calendar,
                  source.resource,
                );
                if (mounted) await _offerReply(message, actions, result);
              }
            : null,
      ),
    );
    return true;
  }

  Future<EditScope?> _editScope(
    EventSource source, {
    EventPatch? patch,
    bool deleting = false,
  }) async {
    if (!source.recurring || patch?.seriesOnly == true) return EditScope.all;
    final scopes = patch?.scopes ?? EditScope.values.toSet();
    final l = Dates(context).l10n;
    return editDialog<EditScope>(
      context,
      _EditChoices<EditScope>(
        title: deleting ? l.deletingSeries : l.modifyingSeries,
        focused: EditScope.values.firstWhere(scopes.contains),
        choices: [
          for (final (label, scope) in [
            (l.onlyThis, EditScope.only),
            (l.thisFollowing, EditScope.following),
            (l.allOccurrences, EditScope.all),
          ])
            (label, scopes.contains(scope) ? scope : null),
        ],
      ),
    );
  }

  Future<void> _update(
    CalendarEditing editing,
    EventSource source,
    EventPatch? patch,
    EditScope scope,
  ) async {
    try {
      await editing.update(source, patch, scope, false);
    } on ResourceConflict {
      if (!mounted) return;
      final l = Dates(context).l10n;
      final overwrite = await editDialog<bool>(
        context,
        _EditChoices<bool>(
          title: l.eventConflict,
          choices: [(l.overwriteEvent, true), (l.discardChanges, false)],
          cancel: false,
          focused: false,
        ),
      );
      if (overwrite == true) {
        await editing.update(source, patch, scope, true);
      } else if (mounted) {
        widget.sync();
      }
    }
  }

  void _stageChange(_PendingChange pending) {
    pending.order = ++_undoOrder;
    pending.timer = Timer(
      _undoDuration,
      () => unawaited(_commitChange(pending)),
    );
    setState(() {
      _pendingChanges.add(pending);
      _operationError = null;
    });
  }

  void _undo(_PendingChange pending) {
    pending.timer.cancel();
    setState(() => _pendingChanges.remove(pending));
  }

  Future<bool> _commitChange(_PendingChange pending) {
    pending.timer.cancel();
    final commit = _performChange(pending);
    _commits.add(commit);
    unawaited(commit.whenComplete(() => _commits.remove(commit)));
    return commit;
  }

  Future<bool> _performChange(_PendingChange pending) async {
    setState(() => pending.saving = true);
    try {
      if (pending.medication case final change?) {
        await pending.editing.saveMedication!(change);
      } else if (pending.decline case final decline?) {
        await decline();
      } else {
        await _update(
          pending.editing,
          pending.source,
          pending.patch,
          pending.scope,
        );
      }
      return true;
    } catch (error) {
      if (mounted) {
        setState(
          () => _operationError = eventWriteError(Dates(context).l10n, error),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _pendingChanges.remove(pending));
    }
  }

  Future<bool> flushPendingDeletes() async {
    final results = await Future.wait([
      ..._commits,
      for (final pending in _pendingChanges.toList())
        if (!pending.saving) _commitChange(pending),
    ]);
    await _preferenceWrites;
    return results.every((saved) => saved);
  }

  void _openDefaults() {
    final editing = widget.editing!;
    unawaited(
      editDialog<void>(
        context,
        DefaultRemindersDialog(
          editing.defaults.$1,
          editing.defaults.$2,
          editing.saveDefaults,
        ),
      ),
    );
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => CalendarSettingsScreen(
            openReminders: widget.editing == null ? null : _openDefaults,
            invitations: widget.invitations,
          ),
        ),
      ),
    );
  }

  Future<T?> _topPanel<T>(
    WidgetBuilder panel, {
    required double maxWidth,
    double maxHeight = double.infinity,
  }) => showInstantDialog<T>(
    context,
    (context) => Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          18,
          // Large text in a short window still leaves room for the rows.
          math.min(75, MediaQuery.sizeOf(context).height / 10),
          18,
          18,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
          child: OutlinedPanel(child: panel(context)),
        ),
      ),
    ),
  );

  Future<void> _search() async {
    final chosen = await _topPanel<({CalendarEvent event, bool keyboard})>(
      (_) => _Search(
        key: const Key('calendar-search-panel'),
        index: widget.index,
        today: _today,
      ),
      maxWidth: 590,
      maxHeight: 520,
    );
    if (!mounted || chosen == null) return;
    final result = chosen.event;
    final day = dayOf(result.start);
    _select(day, time: result.allDay ? null : result.start, pick: true);
    final stop = (day: day, key: eventKey(result));
    setState(() => _cursor = stop);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    // A large calendar loads the period in the background, so the chip may come later.
    final chip = _focusChip();
    await _openEvent(
      chip ?? context,
      result,
      keyboard: chosen.keyboard,
      location: chip == null
          ? Offset((MediaQuery.sizeOf(context).width - 380) / 2, 71)
          : null,
    );
    if (mounted &&
        _cursor == stop &&
        (ModalRoute.of(context)?.isCurrent ?? false)) {
      _focusChip();
    }
  }

  Future<void> _goToDate() async {
    final date = await _topPanel<DateTime>(
      (_) => const _DateJump(),
      maxWidth: 420,
    );
    if (mounted && date != null) _pick(date);
  }

  void _dialog(String title, Widget content) =>
      unawaited(_messageDialog(title, content));

  Future<void> _messageDialog(String title, Widget content) =>
      showInstantDialog<void>(
        context,
        barrierColor: const Color(0x24000000),
        (context) => Center(
          child: Padding(
            padding: const EdgeInsets.all(25),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: scaledExtent(context, 545)),
              child: OutlinedPanel(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 10, 12, 22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DialogHeader(
                          title,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 8),
                        content,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Future<void> _showShortcuts(Dates dates) {
    final l = dates.l10n;
    final editing = widget.editing != null;
    final entries = [
      (l.settings, 'Ctrl+,'),
      (l.menu, 'F10'),
      (l.focusSidebar, 'F9'),
      (l.sidebarMonth, '← → ↑ ↓, Page Up / Page Down, Home, Space / Enter'),
      (l.sidebarNavigation, 'Tab, ↑ / ↓, Home / End, Space / Enter, Esc'),
      if (widget.createCalendar != null) (l.manageCalendars, 'F8'),
      (l.sync, 'F5 / Ctrl+R'),
      if (editing) (l.newEvent, 'Ctrl+N'),
      if (widget.editing?.saveMedication != null) ...[
        (l.medicationChooseType, 'Alt+T'),
        (l.medicationAddPack, 'Alt+A'),
        (l.medicationSummary, 'Alt+S'),
        (l.medicationRecovery, 'Alt+P, Enter'),
      ],
      if (widget.editing?.setDoseTaken != null)
        (l.medicationTakenShortcut, medicationTakenKeys),
      (l.close, 'Ctrl+Q / Ctrl+W'),
      (l.search, 'Ctrl+F'),
      (l.goToDate, 'Ctrl+G'),
      (l.shortcuts, 'Ctrl+?'),
      (l.previous, 'Alt+← / Page Up'),
      (l.next, 'Alt+→ / Page Down'),
      (l.today, 'Alt+↓ / Ctrl+T / Home'),
      (l.changeViews, 'Ctrl+Page Up / Ctrl+Page Down'),
      ('${l.month} / ${l.week} / ${l.agenda}', 'Alt+1 / Alt+2 / Alt+3'),
      (l.changeDays, '← → ↑ ↓'),
      (l.extendSelection, 'Shift+← → ↑ ↓'),
      if (editing) (l.newEventOnDay, 'Enter'),
      (l.nextEvent, 'Tab / Shift+Tab'),
      (l.agendaEvents, '↑ ↓'),
      (l.openEvent, 'Enter'),
      if (editing) (l.deleteEvent, 'Delete'),
      if (editing) (l.undoChange, 'Ctrl+Z'),
      (l.leaveEvent, 'Esc'),
      (l.zoomCalendar, 'Ctrl+Scroll / Ctrl++ / Ctrl+−'),
      (l.resetCalendarZoom, 'Ctrl+0'),
      (l.reminders, ''),
      (l.reminderPrimaryShortcut, 'Enter'),
      (l.reminderDoneForGood, doneForGoodKeys),
      (l.reminderSnoozeShortcut, '1 / 2 / 3 / 4'),
      (l.reminderDismissDose, 'Delete'),
      (l.reminderChoose, '↑ / ↓'),
      (l.reminderEscapeShortcut, 'Esc'),
      (l.reminderUndoShortcut, 'Ctrl+Z'),
    ];
    return _topPanel<void>(
      (context) => CallbackShortcuts(
        bindings: {const _ShortcutsKey(): () => Navigator.pop(context)},
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 10, 12, 22),
          child: ShortcutList(
            header: DialogHeader(
              l.shortcuts,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            entries: entries,
            filterLabel: l.filterShortcuts,
            emptyLabel: l.noShortcuts,
          ),
        ),
      ),
      maxWidth: scaledExtent(context, 545),
    );
  }

  _Window _window(_Range range) {
    var window = _windows.remove(range);
    if (window == null || window.failed) {
      window = _Window(range.$1.windowInWorker(range.$2, range.$3));
    }
    _windows
      ..removeWhere((key, _) => key.$1 != range.$1)
      ..[range] = window;
    while (_windows.length > 6) {
      _windows.remove(_windows.keys.first);
    }
    return window;
  }

  void _loadWindow(
    DateTime first,
    DateTime last,
    List<(DateTime, DateTime)> neighbours,
  ) {
    final range = (widget.index, first, last);
    if (_eventRange == range) return;
    final previous = _eventRange;
    _eventRange = range;
    final index = widget.index;
    if (!index.needsWorker) {
      final result = index.window(first, last);
      _visibleEvents = result.events;
      _windowTruncated = result.truncated;
      return;
    }
    void prefetch() {
      for (final (first, last) in neighbours) {
        _window((index, first, last));
      }
      _window(range);
    }

    final window = _window(range);
    if (window.result case final result?) {
      _visibleEvents = result.events;
      _windowTruncated = result.truncated;
      prefetch();
      return;
    }
    if (previous?.$2 != first || previous?.$3 != last) {
      _visibleEvents = [];
      _windowTruncated = false;
    } else {
      final visible = {
        for (final calendar in widget.calendars)
          if (calendar.available && calendar.visible) calendar.href,
      };
      _visibleEvents = _visibleEvents
          .where((event) => visible.contains(event.calendar.href))
          .toList();
    }
    unawaited(
      window.done.then((_) {
        if (!mounted || _eventRange != range) return;
        setState(() {
          if (window.result case final result?) {
            _visibleEvents = result.events;
            _windowTruncated = result.truncated;
          } else {
            _windowTruncated = true;
          }
        });
        prefetch();
      }),
    );
  }

  Map<ShortcutActivator, VoidCallback> _shortcuts(Dates dates) => {
    if (widget.pendingMedicationWrites.isNotEmpty &&
        _retryingMedication == null)
      const SingleActivator(LogicalKeyboardKey.keyP, alt: true):
          _medicationRecoveryFocus.requestFocus,
    if (widget.editing != null)
      const SingleActivator(LogicalKeyboardKey.keyN, control: true):
          _createToday,
    const SingleActivator(LogicalKeyboardKey.f10): _toggleMenu,
    const SingleActivator(LogicalKeyboardKey.comma, control: true):
        _openSettings,
    const SingleActivator(LogicalKeyboardKey.f9, includeRepeats: false):
        _focusOrHideSidebar,
    if (widget.createCalendar != null)
      const SingleActivator(LogicalKeyboardKey.f8): _manageCalendars,
    const SingleActivator(LogicalKeyboardKey.f5): widget.sync,
    const SingleActivator(LogicalKeyboardKey.keyR, control: true): widget.sync,
    const SingleActivator(LogicalKeyboardKey.keyF, control: true): _search,
    const SingleActivator(LogicalKeyboardKey.keyG, control: true): _goToDate,
    if (widget.editing != null)
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoLast,
    const _ShortcutsKey(): () => _showShortcuts(dates),
    const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () =>
        _stepPeriod(-1),
    const SingleActivator(LogicalKeyboardKey.pageUp): () => _stepPeriod(-1),
    const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () =>
        _stepPeriod(1),
    const SingleActivator(LogicalKeyboardKey.pageDown): () => _stepPeriod(1),
    const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): _goToToday,
    const SingleActivator(LogicalKeyboardKey.keyT, control: true): _goToToday,
    const SingleActivator(LogicalKeyboardKey.home): _goToToday,
    const SingleActivator(LogicalKeyboardKey.pageUp, control: true): () =>
        _stepView(-1),
    const SingleActivator(LogicalKeyboardKey.pageDown, control: true): () =>
        _stepView(1),
    const SingleActivator(LogicalKeyboardKey.digit1, alt: true): () =>
        _setView(CalendarView.month),
    const SingleActivator(LogicalKeyboardKey.digit2, alt: true): () =>
        _setView(CalendarView.week),
    const SingleActivator(LogicalKeyboardKey.digit3, alt: true): () =>
        _setView(CalendarView.agenda),
    if (_view.zoom != null) ...{
      _ZoomKey.larger: () => _changeZoom(1),
      _ZoomKey.smaller: () => _changeZoom(-1),
      _ZoomKey.reset: () => _changeZoom(null),
    },
    if (_view == CalendarView.agenda) ...{
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          _stepPeriod(-1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          _stepPeriod(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _moveCursor(-1),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _moveCursor(1),
    } else
      for (final extend in [false, true]) ...{
        SingleActivator(LogicalKeyboardKey.arrowLeft, shift: extend): () =>
            _stepDay(-1, extend: extend),
        SingleActivator(LogicalKeyboardKey.arrowRight, shift: extend): () =>
            _stepDay(1, extend: extend),
        SingleActivator(LogicalKeyboardKey.arrowUp, shift: extend): () =>
            _view == CalendarView.week
            ? _stepSlot(-1, extend: extend)
            : _stepDay(-7, extend: extend),
        SingleActivator(LogicalKeyboardKey.arrowDown, shift: extend): () =>
            _view == CalendarView.week
            ? _stepSlot(1, extend: extend)
            : _stepDay(7, extend: extend),
      },
  };

  Widget _undoBar(
    String message,
    Dates dates,
    VoidCallback? undo, {
    String? time,
  }) => Container(
    color: ink,
    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: Text(
            message,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white),
          ),
        ),
        if (time != null) ...[
          const SizedBox(width: 5),
          Text(time, style: const TextStyle(color: Colors.white)),
        ],
        const SizedBox(width: 8),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          onPressed: undo,
          child: Text(dates.l10n.undo),
        ),
        if (widget.editing != null)
          const Text('Ctrl+Z', style: TextStyle(color: Colors.white)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    final first = _view == CalendarView.month
        ? dates.monthGridStart(_selected)
        : weekOf(_selected, dates.firstWeekday);
    final last = shiftDays(first, _view.days);
    (DateTime, DateTime) span(DateTime start) =>
        (start, shiftDays(start, _view.days));
    _loadWindow(first, last, [
      for (final step in [1, -1])
        span(
          _view == CalendarView.month
              ? dates.monthGridStart(
                  DateTime.utc(_selected.year, _selected.month + step),
                )
              : shiftDays(first, 7 * step),
        ),
    ]);
    String periodTitle({required bool includeYear}) =>
        _view == CalendarView.week
        ? dates.weekTitle(first, shiftDays(last, -1), includeYear: includeYear)
        : dates.capitalized(
            includeYear ? dates.monthYear(_selected) : dates.month(_selected),
          );
    final period = periodTitle(includeYear: true);
    final shortPeriod = _selected.year == _today.year
        ? periodTitle(includeYear: false)
        : period;

    final displayed = _displayed;
    final editing = widget.editing != null;
    final canCreateOnGrid = editing && _writable.isNotEmpty;
    final selection = _range;
    final view = switch (_view) {
      CalendarView.month => MonthView(
        key: _month,
        first: first,
        selected: _selected,
        markSelected: _picked == _selected,
        today: _today,
        navigation: _navigation,
        zoom: _zoomLevel(GridZoom.month),
        onZoom: _changeZoom,
        events: displayed,
        onSelect: _pick,
        onEvent: _openEvent,
        onCreate: canCreateOnGrid ? _createOnGrid : null,
        onMove: editing ? _move : null,
        cursor: _cursor,
        cursorNode: _eventFocus,
        range: selection,
      ),
      CalendarView.week => WeekView(
        key: _week,
        first: first,
        selected: _selected,
        now: _now,
        navigation: _navigation,
        selectedTime: _selectedTime,
        zoom: _zoomLevel(GridZoom.week),
        onZoom: _changeZoom,
        events: displayed,
        onEvent: _openEvent,
        onCreate: canCreateOnGrid ? _createOnGrid : null,
        onMove: editing ? _move : null,
        cursor: _cursor,
        cursorNode: _eventFocus,
        selection: selection,
      ),
      CalendarView.agenda => AgendaView(
        key: _agenda,
        first: first,
        last: last,
        today: _today,
        selected: _selected,
        navigation: _navigation,
        collapsed:
            CalendarDisplay.of(context)?.preferences.agendaCollapsed ?? false,
        onToggle: _toggleAgenda,
        onSelect: _select,
        events: displayed,
        onEvent: _openEvent,
        cursor: _cursor,
        cursorNode: _eventFocus,
      ),
    };
    final sidebarOpen = _sidebarOpen(context);
    final legend = [
      if (!sidebarOpen && _view != CalendarView.agenda)
        for (final calendar in widget.calendars)
          if (calendar.visible && calendar.available) calendar,
    ];
    final sidebar = sidebarOpen
        ? SizedBox(
            key: const Key('calendar-sidebar'),
            width: scaledExtent(context, 246).clamp(246.0, 420.0),
            child: Focus(
              focusNode: _sidebarFocus,
              skipTraversal: true,
              onKeyEvent: _onSidebarKey,
              child: _Sidebar(
                month: _MiniMonth(
                  key: _miniMonth,
                  selected: _selected,
                  markSelected: _picked == _selected,
                  today: _today,
                  navigation: _navigation,
                  focusNode: _miniFocus,
                  onSelect: _pick,
                  onMonth: _select,
                  onEnter: _pickFromSidebar,
                ),
                calendars: widget.calendars,
                onToggle: widget.toggleCalendar,
                rowFocus: _sidebarRow,
                onRowFocused: _sidebarRowFocused,
              ),
            ),
          )
        : null;

    return CallbackShortcuts(
      bindings: _shortcuts(dates),
      child: Focus(
        focusNode: _calendarFocus,
        autofocus: true,
        onKeyEvent: _onCalendarKey,
        child: Scaffold(
          body: Column(
            children: [
              _header(dates, period, shortPeriod, sidebarOpen),
              if (_windowTruncated)
                _Notice(Icons.info_outline, l.recurrenceLimit),
              if (widget.statusDetail case final detail?)
                _Notice(Icons.sync_problem, detail),
              if (_operationError case final error?)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 150),
                  child: SingleChildScrollView(
                    child: _Notice(Icons.error_outline, error),
                  ),
                ),
              if (widget.editing?.retryMedication != null &&
                  widget.pendingMedicationWrites.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 120),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(8),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (index, pending)
                            in widget.pendingMedicationWrites.indexed)
                          _medicationRecoveryButton(dates, pending, index),
                      ],
                    ),
                  ),
                ),
              if (widget.notice case final notice?)
                _Notice(Icons.schedule, notice),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, size) => Column(
                    children: [
                      Expanded(
                        child: _sidebarFits(context)
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ?sidebar,
                                  Expanded(child: view),
                                ],
                              )
                            : Stack(
                                children: [
                                  Positioned.fill(child: view),
                                  if (sidebar != null)
                                    Positioned(
                                      top: 0,
                                      bottom: 0,
                                      left: 0,
                                      child: sidebar,
                                    ),
                                ],
                              ),
                      ),
                      if (legend.isNotEmpty)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: size.maxHeight / 4,
                          ),
                          child: _CalendarLegend(legend),
                        ),
                    ],
                  ),
                ),
              ),
              for (final pending in _pendingChanges)
                if (!pending.saving)
                  _undoBar(
                    pending.medication?.deleteWhole == true
                        ? l.medicationDeletePending
                        : pending.medication != null
                        ? l.medicationEndPending
                        : pending.patch == null
                        ? l.eventDeleted
                        : l.eventMovePending,
                    dates,
                    () => _undo(pending),
                  ),
              if (_doseUndo case final dose?)
                _undoBar(
                  '${dose.taken ? l.medicationTaken : l.medicationTakenCleared}'
                  ' · ${dose.title}',
                  dates,
                  _doseWriting ? null : () => unawaited(_undoDose()),
                  time: dates.time(dose.time),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    Dates dates,
    String period,
    String shortPeriod,
    bool sidebarOpen,
  ) {
    final l = dates.l10n;
    final views = {
      CalendarView.month: l.month,
      CalendarView.week: l.week,
      CalendarView.agenda: l.agenda,
    };
    return _CalendarHeaderSurface(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final control = scaledExtent(context, headerControlExtent);
          final headingStyle = Theme.of(context).textTheme.headlineSmall!
              .copyWith(fontWeight: FontWeight.w800);
          final todayStyle = controlText(context, 15);
          final viewStyle = controlText(context, 14, FontWeight.w700);

          double textWidth(String text, TextStyle? style) {
            final painter = TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              locale: Localizations.localeOf(context),
            )..layout();
            final width = painter.width.ceilToDouble();
            painter.dispose();
            return width;
          }

          final todayWidth = math.max(
            control,
            textWidth(l.today, todayStyle) + _headerLabelPadding.horizontal,
          );
          final viewWidths = [
            for (final label in views.values)
              math.max(
                60.0,
                textWidth(label, viewStyle) + _headerLabelPadding.horizontal,
              ),
          ];
          final desktop = hasWindowHeader(context);
          final layout = _headerLayout(
            width: constraints.maxWidth,
            control: control,
            minimumButton: scaledExtent(context, 24),
            todayWidth: todayWidth,
            segmentWidth: 2 + viewWidths.reduce((a, b) => a + b),
            fullTitle: textWidth(period, headingStyle),
            shortTitle: textWidth(shortPeriod, headingStyle),
            navigationButtons: widget.editing == null ? 3 : 4,
            desktop: desktop,
          );
          final buttonSize = Size(layout.buttonWidth, control);
          final heading = windowDragArea(
            context,
            Text(
              layout.titleInRow && !layout.fullTitleFits ? shortPeriod : period,
              key: const Key('calendar-period'),
              semanticsLabel: period,
              style: headingStyle,
            ),
          );

          final navigation = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _icon(
                withKeys(l.sidebar, 'F9'),
                Icons.view_sidebar_outlined,
                _toggleSidebar,
                buttonSize,
                selected: sidebarOpen,
              ),
              if (widget.editing != null)
                KeyedSubtree(
                  key: _createButton,
                  child: _icon(
                    withKeys(l.newEvent, 'Ctrl+N'),
                    Icons.add,
                    _createToday,
                    buttonSize,
                  ),
                ),
              const SizedBox(width: 4),
              calendarTooltip(
                withKeys(l.today, 'Home'),
                control: true,
                child: SizedBox(
                  width: todayWidth,
                  height: control,
                  child: OutlinedButton(
                    onPressed: _goToToday,
                    style: OutlinedButton.styleFrom(
                      padding: _headerLabelPadding,
                      textStyle: todayStyle,
                    ),
                    child: Text(l.today),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              _icon(
                withKeys(l.previous, 'Page Up'),
                Icons.chevron_left,
                () => _stepPeriod(-1),
                buttonSize,
              ),
              _icon(
                withKeys(l.next, 'Page Down'),
                Icons.chevron_right,
                () => _stepPeriod(1),
                buttonSize,
              ),
            ],
          );
          final switcher = layout.useMenu
              ? MenuAnchor(
                  style: _headerMenuStyle,
                  menuChildren: [
                    for (final (i, entry) in views.entries.indexed)
                      MenuItemButton(
                        onPressed: () => _setView(entry.key),
                        shortcut: SingleActivator(_viewKeys[i], alt: true),
                        leadingIcon: Icon(
                          Icons.check,
                          color: entry.key == _view ? ink : Colors.transparent,
                        ),
                        child: Semantics(
                          selected: entry.key == _view,
                          child: Text(entry.value),
                        ),
                      ),
                  ],
                  builder: (_, controller, _) => _icon(
                    '${l.changeViews} · ${views[_view]}',
                    switch (_view) {
                      CalendarView.month => Icons.calendar_month_outlined,
                      CalendarView.week => Icons.view_week_outlined,
                      CalendarView.agenda => Icons.view_agenda_outlined,
                    },
                    () => controller.isOpen
                        ? controller.close()
                        : controller.open(),
                    buttonSize,
                    dropdown: true,
                  ),
                )
              : _ViewSwitcher(
                  current: _view,
                  onSelect: _setView,
                  views: views,
                  widths: viewWidths,
                  height: control,
                  style: viewStyle,
                );
          final actions = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _syncIndicator(dates, buttonSize),
              _icon(
                withKeys(l.search, 'Ctrl+F'),
                Icons.search,
                _search,
                buttonSize,
              ),
              _mainMenu(dates, buttonSize),
            ],
          );
          final controls = Row(
            children: [
              navigation,
              const SizedBox(width: _headerGap),
              Expanded(
                child: layout.titleInRow
                    ? Row(
                        children: [
                          Expanded(child: heading),
                          const SizedBox(width: _headerGap),
                          switcher,
                        ],
                      )
                    : Center(child: switcher),
              ),
              const SizedBox(width: _headerGap),
              actions,
            ],
          );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: layout.scrolls
                        ? SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: layout.controlsWidth,
                              child: controls,
                            ),
                          )
                        : controls,
                  ),
                  if (desktop) ...[
                    const SizedBox(width: _headerGap),
                    WindowControls(buttonWidth: layout.buttonWidth),
                  ],
                ],
              ),
              if (!layout.titleInRow) ...[const SizedBox(height: 6), heading],
            ],
          );
        },
      ),
    );
  }

  Widget _syncIndicator(Dates dates, Size buttonSize) {
    final l = dates.l10n;
    final (icon, label) = switch (widget.status) {
      SyncStatus.idle => (Icons.sync, l.sync),
      SyncStatus.busy => (Icons.hourglass_top, l.syncing),
      SyncStatus.done => (Icons.cloud_done_outlined, l.synced),
      SyncStatus.error => (Icons.sync_problem, l.syncError),
    };
    return Semantics(
      liveRegion: true,
      // A disabled icon fades below e-ink contrast, so busy stays enabled but inert.
      child: _icon(
        withKeys(label, 'F5'),
        icon,
        widget.status == SyncStatus.busy ? () {} : widget.sync,
        buttonSize,
      ),
    );
  }

  Widget _mainMenu(Dates dates, Size buttonSize) {
    final l = dates.l10n;
    return MenuAnchor(
      controller: _menu,
      style: _headerMenuStyle,
      menuChildren: [
        MenuItemButton(
          onPressed: widget.sync,
          shortcut: const SingleActivator(LogicalKeyboardKey.f5),
          leadingIcon: const Icon(Icons.sync),
          child: Text(l.sync),
        ),
        MenuItemButton(
          onPressed: _goToDate,
          shortcut: const SingleActivator(
            LogicalKeyboardKey.keyG,
            control: true,
          ),
          leadingIcon: const Icon(Icons.event_outlined),
          child: Text(l.goToDate),
        ),
        MenuItemButton(
          onPressed: _openSettings,
          shortcut: const SingleActivator(
            LogicalKeyboardKey.comma,
            control: true,
          ),
          leadingIcon: const Icon(Icons.settings_outlined),
          child: Text(l.settings),
        ),
        if (widget.createCalendar != null)
          MenuItemButton(
            onPressed: _manageCalendars,
            shortcut: const SingleActivator(LogicalKeyboardKey.f8),
            leadingIcon: const Icon(Icons.calendar_month_outlined),
            child: Text(l.manageCalendars),
          ),
        if (widget.importFile != null)
          MenuItemButton(
            onPressed: importCalendar,
            leadingIcon: const Icon(Icons.file_open_outlined),
            child: Text(l.importCalendarFile),
          ),
        if (widget.exportCalendar != null)
          MenuItemButton(
            onPressed: _exportCalendar,
            leadingIcon: const Icon(Icons.save_alt),
            child: Text(l.exportCalendarFile),
          ),
        MenuItemButton(
          onPressed: widget.openAccount,
          leadingIcon: const Icon(Icons.person_outline),
          child: Text(l.account),
        ),
        MenuItemButton(
          onPressed: () => _showShortcuts(dates),
          shortcut: const SingleActivator(
            LogicalKeyboardKey.question,
            control: true,
          ),
          leadingIcon: const Icon(Icons.keyboard_outlined),
          child: Text(l.shortcuts),
        ),
        MenuItemButton(
          onPressed: () => _dialog(l.about, Text(l.aboutBody)),
          leadingIcon: const Icon(Icons.info_outline),
          child: Text(l.about),
        ),
      ],
      builder: (_, _, _) =>
          _icon(withKeys(l.menu, 'F10'), Icons.menu, _toggleMenu, buttonSize),
    );
  }

  Widget _icon(
    String tooltip,
    IconData icon,
    VoidCallback? onPressed,
    Size buttonSize, {
    bool selected = false,
    bool dropdown = false,
  }) => calendarTooltip(
    tooltip,
    control: true,
    child: IconButton(
      onPressed: onPressed,
      isSelected: selected,
      style: IconButton.styleFrom(
        foregroundColor: ink,
        backgroundColor: Colors.white,
        side: selected || dropdown
            ? BorderSide(color: ink, width: selected ? 2 : 1)
            : BorderSide.none,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        minimumSize: buttonSize,
        fixedSize: buttonSize,
        padding: dropdown || buttonSize.width < buttonSize.height
            ? EdgeInsets.zero
            : null,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: dropdown
          ? FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 17),
                  const Icon(Icons.arrow_drop_down, size: 12),
                ],
              ),
            )
          : Icon(icon, size: 21),
    ),
  );
}

class _CalendarHeaderSurface extends StatelessWidget {
  const _CalendarHeaderSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('calendar-header'),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: ink)),
    ),
    child: Stack(
      children: [
        if (hasWindowHeader(context))
          Positioned.fill(
            child: windowDragArea(context, const SizedBox.expand()),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: child,
        ),
      ],
    ),
  );
}

class _CalendarLegend extends StatelessWidget {
  const _CalendarLegend(this.calendars);

  final List<CalendarInfo> calendars;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('calendar-legend'),
    width: double.infinity,
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: rule)),
    ),
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Wrap(
        spacing: 16,
        runSpacing: 6,
        children: [
          for (final calendar in calendars)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CalendarMarker(calendar, announce: false),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    calendar.name,
                    semanticsLabel: Dates(context).l10n
                        .calendarTooltip(calendar.markerText, calendar.name),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
        ],
      ),
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      color: wash,
      border: Border(bottom: BorderSide(color: rule)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
    child: Row(
      children: [
        Icon(icon, size: 19),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

class _ViewSwitcher extends StatelessWidget {
  const _ViewSwitcher({
    required this.current,
    required this.onSelect,
    required this.views,
    required this.widths,
    required this.height,
    required this.style,
  });

  final CalendarView current;
  final ValueChanged<CalendarView> onSelect;
  final Map<CalendarView, String> views;
  final List<double> widths;
  final double height;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      border: Border.all(color: ink),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, entry) in views.entries.indexed)
          SizedBox(
            width: widths[i],
            height: height - 2,
            child: calendarTooltip(
              withKeys(entry.value, 'Alt+${i + 1}'),
              control: true,
              child: Semantics(
                selected: entry.key == current,
                child: TextButton(
                  onPressed: () => onSelect(entry.key),
                  style: TextButton.styleFrom(
                    shape: const RoundedRectangleBorder(),
                    backgroundColor: entry.key == current ? ink : Colors.white,
                    foregroundColor: entry.key == current ? Colors.white : ink,
                    minimumSize: Size.zero,
                    padding: _headerLabelPadding,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: style,
                  ),
                  child: Text(entry.value),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _MiniMonth extends StatefulWidget {
  const _MiniMonth({
    super.key,
    required this.selected,
    required this.markSelected,
    required this.today,
    required this.navigation,
    required this.focusNode,
    required this.onSelect,
    required this.onMonth,
    required this.onEnter,
  });

  final DateTime selected;
  final bool markSelected;
  final DateTime today;
  final int navigation;
  final FocusNode focusNode;
  final ValueChanged<DateTime> onSelect;
  final ValueChanged<DateTime> onMonth;
  final ValueChanged<DateTime> onEnter;

  @override
  State<_MiniMonth> createState() => _MiniMonthState();
}

class _MiniMonthState extends State<_MiniMonth> {
  // The main view follows the cursor only on Enter, so while browsing the e-ink refreshes just this month.
  DateTime? _cursor;

  DateTime get _shown => _cursor ?? widget.selected;

  @override
  void didUpdateWidget(_MiniMonth old) {
    super.didUpdateWidget(old);
    if (_cursor != null && widget.navigation != old.navigation) {
      _cursor = widget.selected;
    }
  }

  void _focusChanged(bool focused) {
    final focus = FocusManager.instance;
    // An inactive window parks the focus on the root scope and returns it later, so the cursor waits.
    if (!focused && focus.primaryFocus == focus.rootScope) return;
    setState(() => _cursor = focused ? _shown : null);
    if (!focused) return;
    // The title sits above the grid, so the panel scrolls back to its top.
    Scrollable.maybeOf(context)?.position.jumpTo(0);
    _reveal(_shown);
  }

  // A short window or a sync banner can push the cursor's week out of view.
  // Every month has six equal rows, so the layout from before this rebuild still locates it.
  void _reveal(DateTime day) {
    final grid = widget.focusNode.context?.findRenderObject();
    if (grid is! RenderBox || !grid.hasSize) return;
    final week = day.difference(Dates(context).monthGridStart(day)).inDays ~/ 7;
    final height = grid.size.height / 6;
    grid.showOnScreen(
      rect: Rect.fromLTWH(0, week * height, grid.size.width, height),
    );
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (!_plainPress(event)) return KeyEventResult.ignored;
    final cursor = _shown;
    final moved = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => shiftDays(cursor, -1),
      LogicalKeyboardKey.arrowRight => shiftDays(cursor, 1),
      LogicalKeyboardKey.arrowUp => shiftDays(cursor, -7),
      LogicalKeyboardKey.arrowDown => shiftDays(cursor, 7),
      LogicalKeyboardKey.pageUp => shiftMonths(cursor, -1),
      LogicalKeyboardKey.pageDown => shiftMonths(cursor, 1),
      LogicalKeyboardKey.home => widget.today,
      _ => null,
    };
    if (moved != null) {
      setState(() => _cursor = moved);
      _reveal(moved);
      return KeyEventResult.handled;
    }
    if (event.logicalKey
        case LogicalKeyboardKey.enter ||
            LogicalKeyboardKey.numpadEnter ||
            LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) widget.onEnter(cursor);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    final shown = _shown;
    final first = dates.monthGridStart(shown);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                dates.capitalized(dates.monthYear(shown)),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            calendarTooltip(
              l.previous,
              control: true,
              child: IconButton(
                onPressed: () =>
                    widget.onMonth(DateTime.utc(shown.year, shown.month - 1)),
                icon: const Icon(Icons.chevron_left, size: 17),
                visualDensity: VisualDensity.compact,
              ),
            ),
            calendarTooltip(
              l.next,
              control: true,
              child: IconButton(
                onPressed: () =>
                    widget.onMonth(DateTime.utc(shown.year, shown.month + 1)),
                icon: const Icon(Icons.chevron_right, size: 17),
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            if (dates.weekNumbers) const Spacer(),
            for (var i = 0; i < 7; i++)
              Expanded(
                child: ColoredBox(
                  color: isWeekend(shiftDays(first, i))
                      ? nonWorkingWash
                      : Colors.white,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        dates.weekday(shiftDays(first, i)),
                        style: const TextStyle(
                          fontSize: 12,
                          color: secondaryInk,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Focus(
          focusNode: widget.focusNode,
          descendantsAreTraversable: false,
          onFocusChange: _focusChanged,
          onKeyEvent: _onKey,
          child: Column(
            children: [
              for (var row = 0; row < 6; row++)
                Row(
                  children: [
                    if (dates.weekNumbers)
                      Expanded(
                        child: WeekNumber(
                          dates.weekNumber(shiftDays(first, row * 7)),
                        ),
                      ),
                    for (var column = 0; column < 7; column++)
                      Expanded(
                        child: _miniDay(
                          context,
                          shiftDays(first, row * 7 + column),
                          dates,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _miniDay(BuildContext context, DateTime day, Dates dates) {
    final current = day == widget.today;
    final picked = widget.markSelected && day == widget.selected;
    final outside = day.month != _shown.month;
    final holiday = czechPublicHoliday(day);
    final nonWorking = isWeekend(day) || holiday != null;
    // Today is already filled with ink, so picking it draws a ring around it.
    final ring = current && picked ? 3.0 : 0.0;
    final button = DayNumberButton(
      day,
      label: dates.dayWithHoliday(day, holiday),
      today: current,
      marked: picked,
      muted: outside,
      onPressed: () => widget.onSelect(day),
      minimumSize: Size(0, scaledExtent(context, 29) - 2 * ring),
      padding: EdgeInsets.zero,
      fontSize: 13,
    );
    final markedButton = holiday != null && current
        ? Stack(
            fit: StackFit.passthrough,
            children: [
              button,
              const Positioned(
                key: Key('mini-today-holiday-underline'),
                left: 4,
                right: 4,
                bottom: 2,
                height: 2,
                child: IgnorePointer(child: ColoredBox(color: Colors.white)),
              ),
            ],
          )
        : button;
    final inner = FocusOutline(
      enabled: day == _cursor,
      child: ring == 0
          ? markedButton
          : DecoratedBox(
              key: const Key('mini-picked-today'),
              decoration: BoxDecoration(
                border: Border.all(color: ink),
                borderRadius: BorderRadius.circular(4 + ring),
              ),
              child: Padding(
                padding: EdgeInsets.all(ring),
                child: markedButton,
              ),
            ),
    );
    final cell = !nonWorking
        ? inner
        : DecoratedBox(
            decoration: BoxDecoration(
              color: nonWorkingWash,
              border: holiday != null && !current
                  ? Border(
                      bottom: BorderSide(
                        color: outside ? secondaryInk : ink,
                        width: 2,
                      ),
                    )
                  : null,
            ),
            child: inner,
          );
    return holiday == null
        ? cell
        : calendarTooltip(
            dates.holidayFull(holiday),
            announce: false,
            child: cell,
          );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.month,
    required this.calendars,
    required this.onToggle,
    required this.rowFocus,
    required this.onRowFocused,
  });

  final Widget month;
  final List<CalendarInfo> calendars;
  final void Function(Uri, bool) onToggle;
  final FocusNode Function(Uri) rowFocus;
  final ValueChanged<Uri> onRowFocused;

  @override
  Widget build(BuildContext context) {
    final l = Dates(context).l10n;
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(right: BorderSide(color: ink)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            month,
            const SizedBox(height: 13),
            const Divider(color: ink),
            const SizedBox(height: 10),
            Text(
              l.calendars,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            if (calendars.isEmpty) Text(l.noCalendars),
            for (final calendar in calendars)
              FocusOutlineWhenFocused(
                key: ValueKey(calendar.href),
                child: _calendarRow(
                  calendar,
                  l.readOnly,
                  l.calendarUnavailable,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _calendarRow(
    CalendarInfo calendar,
    String readOnly,
    String unavailable,
  ) => TextButton(
    focusNode: calendar.available ? rowFocus(calendar.href) : null,
    onFocusChange: (focused) {
      if (focused) onRowFocused(calendar.href);
    },
    onPressed: calendar.available
        ? () => onToggle(calendar.href, !calendar.visible)
        : null,
    style: TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
      alignment: Alignment.centerLeft,
    ).copyWith(foregroundBuilder: withoutFocusLayer),
    child: Row(
      children: [
        Icon(
          calendar.visible
              ? Icons.check_box_outlined
              : Icons.check_box_outline_blank,
          size: 19,
        ),
        const SizedBox(width: 9),
        CalendarMarker(calendar),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            calendar.available
                ? calendar.name
                : '${calendar.name} · $unavailable',
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (!calendar.available)
          calendarTooltip(
            unavailable,
            child: Icon(
              Icons.cloud_off_outlined,
              size: 16,
              semanticLabel: unavailable,
            ),
          )
        else if (calendar.readOnly)
          calendarTooltip(
            readOnly,
            child: Icon(Icons.lock_outline, size: 14, semanticLabel: readOnly),
          ),
      ],
    ),
  );
}

class _Search extends StatefulWidget {
  const _Search({super.key, required this.index, required this.today});

  final EventIndex index;
  final DateTime today;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  List<CalendarEvent> _hits = [];
  String _term = '';
  int _searchGeneration = 0;
  bool _searching = false;
  bool _inFlight = false;
  String? _queued;
  int _active = 0;
  final _activeRow = GlobalKey();

  void _moveActive(int delta) {
    if (_hits.isEmpty) return;
    setState(() => _active = (_active + delta).clamp(0, _hits.length - 1));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_activeRow.currentContext case final row? when row.mounted) {
        revealFocus(row);
      }
    });
  }

  void _search(String input) {
    _searchGeneration++;
    final index = widget.index;
    final worker = index.needsWorker && input.trim().isNotEmpty;
    setState(() {
      _term = input.trim();
      _searching = worker;
      _hits = worker ? [] : index.search(input, widget.today);
      _active = 0;
    });
    // The worker answers in turn, so typing would queue a search for every keystroke.
    _queued = worker ? input : null;
    if (!_inFlight) unawaited(_runQueued());
  }

  Future<void> _runQueued() async {
    final input = _queued;
    if (input == null || !mounted) return;
    _queued = null;
    final generation = _searchGeneration;
    _inFlight = true;
    try {
      final hits = await widget.index.searchInWorker(input, widget.today);
      if (mounted && generation == _searchGeneration) {
        setState(() {
          _hits = hits;
          _searching = false;
          _active = 0;
        });
      }
    } finally {
      _inFlight = false;
      unawaited(_runQueued());
    }
  }

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.all(13),
          child: Row(
            children: [
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                        _moveActive(1),
                    const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                        _moveActive(-1),
                    const SingleActivator(LogicalKeyboardKey.pageDown): () =>
                        _moveActive(5),
                    const SingleActivator(LogicalKeyboardKey.pageUp): () =>
                        _moveActive(-5),
                  },
                  child: TextField(
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: l.search,
                      hintText: l.searchHint,
                      helperText: _hits.length > 1 ? l.searchKeys : null,
                      prefixIcon: const Icon(Icons.search),
                    ),
                    onChanged: _search,
                    onSubmitted: (_) {
                      if (_hits.isNotEmpty) {
                        Navigator.pop(context, (
                          event: _hits[_active],
                          keyboard: true,
                        ));
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const CloseDialogButton(),
            ],
          ),
        ),
        if (!_searching && _term.isNotEmpty && _hits.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Text(l.noResults),
          ),
        if (_hits.isNotEmpty)
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: _hits.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final event = _hits[i];
                return FocusOutline(
                  key: i == _active ? _activeRow : null,
                  enabled: i == _active,
                  child: TextButton(
                    onPressed: () =>
                        Navigator.pop(context, (event: event, keyboard: false)),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                    child: Row(
                      children: [
                        CalendarMarker(event.calendar),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                eventTitle(event, l),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                dates.range(event, widget.today),
                                style: const TextStyle(color: secondaryInk),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _DateJump extends StatefulWidget {
  const _DateJump();

  @override
  State<_DateJump> createState() => _DateJumpState();
}

class _DateJumpState extends State<_DateJump> {
  bool _invalid = false;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final l = dates.l10n;
    return Padding(
      padding: const EdgeInsets.all(13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              autofocus: true,
              decoration: InputDecoration(
                labelText: l.goToDate,
                hintText: dates.dateHint,
                errorText: _invalid ? l.invalidDate : null,
                prefixIcon: const Icon(Icons.event_outlined),
              ),
              onChanged: (_) {
                if (_invalid) setState(() => _invalid = false);
              },
              onSubmitted: (input) {
                final date = parseDateInput(input, dates);
                if (date == null) {
                  setState(() => _invalid = true);
                } else {
                  Navigator.pop(context, date);
                }
              },
            ),
          ),
          const SizedBox(width: 8),
          const CloseDialogButton(),
        ],
      ),
    );
  }
}

class _PendingChange {
  _PendingChange(
    this.source,
    this.scope,
    this.editing, {
    this.patch,
    this.decline,
    this.medication,
  });

  final EventSource source;
  final EditScope scope;
  final CalendarEditing editing;
  final EventPatch? patch;
  final Future<void> Function()? decline;
  final MedicationChange? medication;
  late final Timer timer;
  late final int order;
  bool saving = false;

  bool covers(CalendarEvent event) {
    final other = event.source;
    if (medication case final change?) {
      return other != null &&
          medicationIdOf(other.master) == change.state.id &&
          !event.start.isBefore(change.cutoff!);
    }
    if (other?.resource.href != source.resource.href) return false;
    return switch (scope) {
      EditScope.only => other!.anchor == source.anchor,
      EditScope.following => !other!.anchor.isBefore(source.anchor),
      EditScope.all => true,
    };
  }
}

class _EditChoices<T> extends StatelessWidget {
  const _EditChoices({
    required this.title,
    required this.choices,
    this.cancel = true,
    this.focused,
  });

  final String title;
  final List<(String, T?)> choices;
  final bool cancel;
  // Without it Cancel has the focus, so Enter never picks a change by accident.
  final T? focused;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: cancel,
    child: dialogPanel(
      context,
      title: title,
      children: [
        const SizedBox(height: 12),
        for (final (label, value) in choices)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: OutlinedButton(
              autofocus: value != null && value == focused,
              onPressed: value == null
                  ? null
                  : () => Navigator.pop(context, value),
              child: Text(label),
            ),
          ),
        if (cancel)
          escButton(
            Dates(context).l10n.cancel,
            () => Navigator.pop(context),
            autofocus: focused == null,
          ),
      ],
      width: 455,
    ),
  );
}
