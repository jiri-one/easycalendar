import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_preferences.dart';
import '../core/calendar_time.dart';
import '../core/medication_metadata.dart';
import '../core/reminders.dart';
import '../l10n/app_localizations.dart';
import '../platform/desktop.dart';
import 'calendar_display.dart';
import 'calendar_views.dart' show revealFocus;
import 'event_editor.dart' show eventWriteError;
import 'presentation.dart';

const doneForGoodKeys = 'Shift+Enter';

class ReminderSeriesWriteError {
  const ReminderSeriesWriteError(this.cause);

  final Object cause;
}

class ReminderCardState {
  const ReminderCardState({
    required this.now,
    required this.zone,
    this.preferences = const CalendarPreferences(),
    this.due = const [],
    this.preview,
    this.canUndo = false,
    this.saving = false,
    this.undoing = false,
    this.error,
    this.focused = false,
    this.maxHeight = 1048,
  });

  final DateTime now;
  final tz.Location zone;
  final CalendarPreferences preferences;
  final List<Reminder> due;
  final Reminder? preview;
  final bool canUndo;
  final bool saving;
  final bool undoing;
  final Object? error;
  final bool focused;
  final int maxHeight;

  bool get visible => due.isNotEmpty || preview != null || canUndo || saving;
}

class ReminderApp extends StatelessWidget {
  const ReminderApp({
    super.key,
    required this.desktop,
    required this.state,
    required this.onSurfaceChanged,
    required this.onPrimary,
    required this.onDoneForGood,
    required this.onDismiss,
    required this.onSnooze,
    required this.onEscape,
    required this.onUndo,
  });

  final DesktopAppearance desktop;
  final ValueListenable<ReminderCardState> state;
  final void Function(bool visible, int height) onSurfaceChanged;
  final void Function(Reminder) onPrimary;
  final void Function(Reminder) onDoneForGood;
  final void Function(Reminder) onDismiss;
  final void Function(Reminder, Duration) onSnooze;
  final VoidCallback onEscape;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: state,
    builder: (context, value, _) {
      final preferences = value.preferences;
      final scale = desktop.textScaleFor(preferences);
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: desktop.localeFor(preferences.language),
        theme: calendarTheme(
          preferences.fontFamily ?? desktop.family,
          controlScale: math.max(1, scale),
        ),
        themeAnimationDuration: Duration.zero,
        // A navigator's initial route requests focus before the native card has it.
        builder: (context, _) => CalendarDisplay(
          desktop: desktop,
          preferences: preferences,
          save: null,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: Overlay.wrap(
              child: _ReminderSurface(app: this, state: value),
            ),
          ),
        ),
      );
    },
  );
}

class _ReminderSurface extends StatefulWidget {
  const _ReminderSurface({required this.app, required this.state});

  final ReminderApp app;
  final ReminderCardState state;

  @override
  State<_ReminderSurface> createState() => _ReminderSurfaceState();
}

class _ReminderSurfaceState extends State<_ReminderSurface> {
  final _focus = FocusNode(debugLabel: 'Reminder card');
  final _rows = <String, GlobalKey>{};
  String? _selected;
  (bool, int)? _reported;

  ReminderCardState get state => widget.state;
  bool get _preview => state.due.isEmpty && state.preview != null;
  bool get _visible => state.visible;
  Reminder? get _current =>
      state.due.where((reminder) => reminder.key == _selected).firstOrNull;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(closeTooltipsOnEscape);
    _focus.addListener(_focusChanged);
    _selectCurrent();
    if (state.focused) _requestCardFocus();
  }

  @override
  void didUpdateWidget(_ReminderSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selectCurrent();
    if (!state.focused || !_visible) {
      _focus.unfocus();
    } else if (!oldWidget.state.focused || !oldWidget.state.visible) {
      _requestCardFocus();
    }
  }

  void _selectCurrent() {
    if (!state.due.any((reminder) => reminder.key == _selected)) {
      _selected = state.due.firstOrNull?.key;
      // The list keeps its scroll offset.
      if (_selected case final key?) _reveal(key);
    }
    final keys = {for (final reminder in state.due) reminder.key};
    _rows.removeWhere((key, _) => !keys.contains(key));
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(closeTooltipsOnEscape);
    _focus.dispose();
    super.dispose();
  }

  void _requestCardFocus() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && state.focused && _visible) _focus.requestFocus();
  });

  void _report(bool visible, int height) {
    final next = (visible, height);
    if (_reported == next) return;
    _reported = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _reported == next && visible == _visible) {
        widget.app.onSurfaceChanged(visible, height);
      }
    });
  }

  void _act(void Function(Reminder) action) {
    if (_current case final reminder?) action(reminder);
  }

  void _doneForGood() => _act((reminder) {
    if (reminder.canEndSeries) widget.app.onDoneForGood(reminder);
  });

  void _key(VoidCallback action) {
    if (state.focused && _visible) action();
  }

  void _move(int step) {
    if (state.due.length < 2) return;
    final index = state.due.indexWhere((reminder) => reminder.key == _selected);
    final reminder = state.due[(index + step) % state.due.length];
    setState(() => _selected = reminder.key);
    _reveal(reminder.key);
  }

  void _reveal(String key) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_rows[key]?.currentContext case final row? when mounted) {
      revealFocus(row);
    }
  });

  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
    ])
      SingleActivator(key, includeRepeats: false): () =>
          _key(() => _act(widget.app.onPrimary)),
    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
    ])
      SingleActivator(key, shift: true, includeRepeats: false): () =>
          _key(_doneForGood),
    for (final (index, keys) in [
      [LogicalKeyboardKey.digit1, LogicalKeyboardKey.numpad1],
      [LogicalKeyboardKey.digit2, LogicalKeyboardKey.numpad2],
      [LogicalKeyboardKey.digit3, LogicalKeyboardKey.numpad3],
      [LogicalKeyboardKey.digit4, LogicalKeyboardKey.numpad4],
    ].indexed)
      for (final key in keys)
        SingleActivator(key, includeRepeats: false): () => _key(
          () => _act(
            (reminder) => widget.app.onSnooze(
              reminder,
              Duration(minutes: [5, 15, 30, 60][index]),
            ),
          ),
        ),
    const SingleActivator(
      LogicalKeyboardKey.delete,
      includeRepeats: false,
    ): () => _key(
      () => _act((reminder) {
        if (reminder.isDose) widget.app.onDismiss(reminder);
      }),
    ),
    const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
        _key(() => _move(-1)),
    const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
        _key(() => _move(1)),
    const SingleActivator(
      LogicalKeyboardKey.escape,
      includeRepeats: false,
    ): () =>
        _key(widget.app.onEscape),
    const SingleActivator(
      LogicalKeyboardKey.keyZ,
      control: true,
      includeRepeats: false,
    ): () => _key(() {
      if (state.canUndo && !state.undoing && !_preview) {
        widget.app.onUndo();
      }
    }),
  };

  Widget _row(Reminder reminder, int count) {
    final selected = reminder.key == _selected;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Semantics(
        selected: selected,
        child: InkWell(
          canRequestFocus: false,
          onTap: _preview
              ? null
              : () => setState(() => _selected = reminder.key),
          child: FocusOutline(
            key: _rows.putIfAbsent(reminder.key, GlobalKey.new),
            enabled:
                count > 1 && selected ||
                state.focused && _focus.hasPrimaryFocus && count == 1,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: _ReminderDetails(
                reminder: reminder,
                state: state,
                leading: count > 1
                    ? Icon(
                        selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 22,
                        color: ink,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final l = AppLocalizations.of(context);
    final current = _current;
    final items = _preview ? [state.preview!] : state.due;
    final showUndo = state.canUndo && !_preview;
    final showSaving = state.saving && !_preview;
    // Doses of one plan differ only by time, so a list names the chosen one.
    final doseTime = current != null && current.isDose && items.length > 1
        ? Dates(context)
              .time(tz.TZDateTime.from(current.event.start, state.zone))
        : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (items.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  _preview
                      ? l.reminderPreview
                      : '${l.reminders}${items.length > 1 ? ' · ${items.length}' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                if (items.length > 1)
                  Text(
                    l.reminderChooseHint,
                    style: const TextStyle(fontSize: 12),
                  ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              // Keeps row ink inside the scroll viewport.
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    for (final reminder in items) _row(reminder, items.length),
                  ],
                ),
              ),
            ),
          ),
        ],
        if (state.error case final error?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(switch (error) {
              MedicationDoseProblem() => eventWriteError(l, error),
              ReminderSeriesWriteError(cause: ResourceConflict()) =>
                l.reminderConflict,
              ReminderSeriesWriteError(:final cause) => eventWriteError(
                l,
                cause,
                fallbackMessage: l.reminderActionError,
              ),
              _ => l.reminderActionError,
            }),
          ),
        if (current != null) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: const Key('reminder-primary'),
                  onPressed: () => _act(widget.app.onPrimary),
                  child: Text(
                    withKeys(
                      doseTime != null
                          ? l.reminderDoseTaken(doseTime)
                          : current.isDose
                          ? l.medicationTaken
                          : l.done,
                      'Enter',
                    ),
                  ),
                ),
                if (current.canEndSeries)
                  OutlinedButton(
                    key: const Key('reminder-done-for-good'),
                    onPressed: _doneForGood,
                    child: Text(
                      withKeys(l.reminderDoneForGood, doneForGoodKeys),
                      textAlign: TextAlign.center,
                    ),
                  ),
                if (current.isDose)
                  OutlinedButton(
                    key: const Key('reminder-dismiss'),
                    onPressed: () => _act(widget.app.onDismiss),
                    child: Text(
                      withKeys(
                        doseTime != null
                            ? l.reminderDismissDoseAt(doseTime)
                            : l.reminderDismissDose,
                        'Delete',
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(l.reminderSnooze, style: const TextStyle(fontSize: 13)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Row(
              children: [
                for (final (index, minutes) in [5, 15, 30, 60].indexed) ...[
                  if (index > 0) const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      key: Key('reminder-snooze-$minutes'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 6,
                        ),
                      ),
                      onPressed: () => _act(
                        (reminder) => widget.app.onSnooze(
                          reminder,
                          Duration(minutes: minutes),
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '$minutes min',
                            style: const TextStyle(fontSize: 14),
                          ),
                          Text(
                            '${index + 1}',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (showUndo || showSaving)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Wrap(
              spacing: 12,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (showUndo)
                  OutlinedButton(
                    key: const Key('reminder-undo'),
                    onPressed: state.undoing ? null : widget.app.onUndo,
                    child: Text(withKeys(l.undo, 'Ctrl+Z')),
                  ),
                if (showSaving)
                  Text(l.reminderSaving)
                else if (items.isEmpty && showUndo)
                  Text(l.reminderUndoAvailable),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: TextButton(
            key: const Key('reminder-escape'),
            onPressed: widget.app.onEscape,
            child: Text(
              withKeys(current == null ? l.close : l.reminderHide, 'Esc'),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) {
      _report(false, 1);
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.topLeft,
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: 440,
        maxWidth: 440,
        minHeight: 0,
        // Window height is the previous measurement, so it cannot constrain this one.
        // Flutter's GTK display is logical-sized and goes stale after a monitor reconnects.
        maxHeight: state.maxHeight.toDouble(),
        child: _MeasureReminder(
          onHeight: (height) => _report(true, height),
          child: RepaintBoundary(
            key: const Key('reminder-surface'),
            child: Material(
              color: Colors.white,
              shape: Border.all(color: ink, width: 2),
              child: ExcludeFocus(
                excluding: !state.focused,
                child: CallbackShortcuts(
                  bindings: _shortcuts,
                  child: Focus(
                    focusNode: _focus,
                    onKeyEvent: (_, event) =>
                        event is KeyRepeatEvent &&
                            event.logicalKey != LogicalKeyboardKey.arrowUp &&
                            event.logicalKey != LogicalKeyboardKey.arrowDown &&
                            event.logicalKey != LogicalKeyboardKey.tab
                        ? KeyEventResult.handled
                        : KeyEventResult.ignored,
                    // Enter on a focused button presses it, not the primary action.
                    child: Shortcuts(
                      shortcuts: const {
                        SingleActivator(
                          LogicalKeyboardKey.enter,
                          includeRepeats: false,
                        ): ActivateIntent(),
                        SingleActivator(
                          LogicalKeyboardKey.numpadEnter,
                          includeRepeats: false,
                        ): ActivateIntent(),
                      },
                      child: _content(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReminderDetails extends StatelessWidget {
  const _ReminderDetails({
    required this.reminder,
    required this.state,
    this.leading,
  });

  final Reminder reminder;
  final ReminderCardState state;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final dates = Dates(context);
    final text = reminderText(
      reminder,
      now: state.now,
      zone: state.zone,
      language: Localizations.localeOf(context).languageCode,
    );
    final event = reminder.event;
    final local = CalendarEvent(
      calendar: event.calendar,
      start: event.allDay
          ? event.start
          : tz.TZDateTime.from(event.start, state.zone),
      end: event.allDay ? event.end : tz.TZDateTime.from(event.end, state.zone),
      allDay: event.allDay,
      title: event.title,
    );
    final lines = reminder.isDose || reminder.isEvening
        ? text.lines.take(1)
        : text.lines;
    final notes = event.notes
        .split('\n')
        .map((line) => line.trim())
        .where((line) => !lines.contains(line))
        .join('\n')
        .trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (leading case final leading?) ...[
              leading,
              const SizedBox(width: 8),
            ],
            CalendarMarker(event.calendar),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text.title,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        for (final line in lines)
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(line)),
        const SizedBox(height: 8),
        Text(
          dates.range(local, dayOf(tz.TZDateTime.from(state.now, state.zone))),
        ),
        if (event.location.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(event.location.trim()),
          ),
        if (notes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              notes,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: secondaryInk),
            ),
          ),
      ],
    );
  }
}

class _MeasureReminder extends SingleChildRenderObjectWidget {
  const _MeasureReminder({required this.onHeight, required super.child});

  final ValueChanged<int> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ReminderHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, _ReminderHeight renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _ReminderHeight extends RenderProxyBox {
  _ReminderHeight(this.onHeight);

  ValueChanged<int> onHeight;

  @override
  void performLayout() {
    super.performLayout();
    onHeight(size.height.ceil());
  }
}
