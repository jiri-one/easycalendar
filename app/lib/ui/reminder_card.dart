import 'dart:math' as math;
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_preferences.dart';
import '../core/calendar_time.dart';
import '../core/reminders.dart';
import '../l10n/app_localizations.dart';
import '../platform/desktop.dart';
import 'calendar_display.dart';
import 'presentation.dart';

class ReminderCardState {
  const ReminderCardState({
    required this.now,
    required this.zone,
    this.preferences = const CalendarPreferences(),
    this.due = const [],
    this.preview,
    this.undo,
    this.busy = false,
    this.error = false,
    this.focused,
  });

  final DateTime now;
  final tz.Location zone;
  final CalendarPreferences preferences;
  final List<Reminder> due;
  final Reminder? preview;
  final Reminder? undo;
  final bool busy;
  final bool error;
  final bool? focused;
}

class ReminderApp extends StatelessWidget {
  const ReminderApp({
    super.key,
    required this.desktop,
    required this.state,
    required this.onSurfaceChanged,
    required this.onPrimary,
    required this.onDismiss,
    required this.onSnooze,
    required this.onEscape,
    required this.onUndo,
  });

  final DesktopAppearance desktop;
  final ValueListenable<ReminderCardState> state;
  final void Function(bool visible, int height) onSurfaceChanged;
  final void Function(Reminder) onPrimary;
  final void Function(Reminder) onDismiss;
  final void Function(Reminder, Duration) onSnooze;
  final VoidCallback onEscape;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: state,
    builder: (context, value, _) {
      final preferences = value.preferences;
      final language = switch (preferences.language) {
        CalendarLanguage.cs => 'cs',
        CalendarLanguage.en => 'en',
        CalendarLanguage.system => calendarMessageLanguage(desktop.messages),
      };
      final family = preferences.fontFamily;
      final points = family == null ? desktop.points : preferences.fontPoints;
      final scale = points * (96 / 72) / 14 * desktop.textScale;
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: language == null ? null : Locale(language),
        theme: calendarTheme(
          family ?? desktop.family,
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

class _ReminderSurfaceState extends State<_ReminderSurface>
    with WidgetsBindingObserver {
  final _focus = FocusNode(debugLabel: 'Reminder card');
  final _rows = <String, GlobalKey>{};
  String? _selected;
  bool _nativeFocus = false;
  (bool, int)? _reported;

  ReminderCardState get state => widget.state;
  bool get _preview => state.due.isEmpty && state.preview != null;
  bool get _visible =>
      state.due.isNotEmpty || state.preview != null || state.undo != null;
  Reminder? get _current =>
      state.due.where((reminder) => reminder.key == _selected).firstOrNull;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_focusChanged);
    _selectCurrent();
  }

  @override
  void didUpdateWidget(_ReminderSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _selectCurrent();
    if (!_visible) {
      _nativeFocus = false;
    } else if (state.focused case final focused?
        when focused != oldWidget.state.focused) {
      _setFocus(focused);
    }
  }

  void _selectCurrent() {
    if (!state.due.any((reminder) => reminder.key == _selected)) {
      _selected = state.due.firstOrNull?.key;
    }
    final keys = {for (final reminder in state.due) reminder.key};
    _rows.removeWhere((key, _) => !keys.contains(key));
  }

  void _focusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    super.dispose();
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (state.focused != null || event.viewId != View.of(context).viewId) {
      return;
    }
    _setFocus(event.state == ViewFocusState.focused);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.state.focused == null && state != AppLifecycleState.resumed) {
      _setFocus(false);
    }
  }

  void _setFocus(bool focused) {
    if (!mounted) return;
    setState(() => _nativeFocus = focused);
    if (focused && _visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _nativeFocus && _visible) _focus.requestFocus();
      });
    } else {
      FocusManager.instance.rootScope.requestScopeFocus();
    }
  }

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
    if (_current case final reminder? when !state.busy) action(reminder);
  }

  void _key(VoidCallback action) {
    if (_nativeFocus && _visible && !state.busy) action();
  }

  void _move(int step) {
    if (state.due.length < 2) return;
    final index = state.due.indexWhere((reminder) => reminder.key == _selected);
    final reminder = state.due[(index + step) % state.due.length];
    setState(() => _selected = reminder.key);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_rows[reminder.key]?.currentContext case final row? when mounted) {
        Scrollable.ensureVisible(row, alignment: 0.5);
      }
    });
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
    ])
      SingleActivator(key, includeRepeats: false): () =>
          _key(() => _act(widget.app.onPrimary)),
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
      if (state.undo != null && !_preview) {
        widget.app.onUndo();
      }
    }),
  };

  Widget _content(BuildContext context) {
    final l = AppLocalizations.of(context);
    final current = _current;
    final items = _preview ? [state.preview!] : state.due;
    final enabled = !state.busy;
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
                    withKeys(l.reminderChoose, '↑ ↓'),
                    style: const TextStyle(fontSize: 12),
                  ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final reminder in items)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: Semantics(
                        selected: reminder.key == _selected,
                        child: InkWell(
                          canRequestFocus: false,
                          onTap: _preview
                              ? null
                              : () => setState(() => _selected = reminder.key),
                          child: FocusOutline(
                            key: _rows.putIfAbsent(reminder.key, GlobalKey.new),
                            enabled:
                                items.length > 1 && reminder.key == _selected ||
                                _nativeFocus &&
                                    _focus.hasPrimaryFocus &&
                                    items.length == 1,
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: _ReminderDetails(
                                reminder: reminder,
                                state: state,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
        if (state.error)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              l.reminderActionError,
              semanticsLabel: l.reminderActionError,
            ),
          ),
        if (state.busy)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(l.reminderSaving),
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
                  onPressed: enabled ? () => _act(widget.app.onPrimary) : null,
                  child: Text(
                    withKeys(
                      current.isDose ? l.medicationTaken : l.done,
                      'Enter',
                    ),
                  ),
                ),
                if (current.isDose)
                  OutlinedButton(
                    key: const Key('reminder-dismiss'),
                    onPressed: enabled
                        ? () => _act(widget.app.onDismiss)
                        : null,
                    child: Text(withKeys(l.reminderDismissDose, 'Delete')),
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
                      onPressed: enabled
                          ? () => _act(
                              (reminder) => widget.app.onSnooze(
                                reminder,
                                Duration(minutes: minutes),
                              ),
                            )
                          : null,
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
        if (state.undo != null && !_preview)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (items.isEmpty) Text(l.reminderUndoAvailable),
                OutlinedButton(
                  key: const Key('reminder-undo'),
                  onPressed: enabled ? widget.app.onUndo : null,
                  child: Text(withKeys(l.undo, 'Ctrl+Z')),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: TextButton(
            key: const Key('reminder-escape'),
            onPressed: enabled ? widget.app.onEscape : null,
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
    final display = View.of(context).display;
    final maxHeight = math.max(
      240.0,
      display.size.height / display.devicePixelRatio - 48,
    );
    return Align(
      alignment: Alignment.topLeft,
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: 440,
        maxWidth: 440,
        minHeight: 0,
        // Window height is the previous measurement, so it cannot constrain this one.
        maxHeight: maxHeight,
        child: _MeasureReminder(
          onHeight: (height) => _report(true, height),
          child: RepaintBoundary(
            key: const Key('reminder-surface'),
            child: Material(
              color: Colors.white,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: ink, width: 2),
                ),
                child: Listener(
                  onPointerDown: (_) => _setFocus(true),
                  child: ExcludeFocus(
                    excluding: !_nativeFocus,
                    child: CallbackShortcuts(
                      bindings: _shortcuts,
                      child: Focus(
                        focusNode: _focus,
                        onKeyEvent: (_, event) =>
                            event is KeyRepeatEvent &&
                                event.logicalKey !=
                                    LogicalKeyboardKey.arrowUp &&
                                event.logicalKey !=
                                    LogicalKeyboardKey.arrowDown &&
                                event.logicalKey != LogicalKeyboardKey.tab
                            ? KeyEventResult.handled
                            : KeyEventResult.ignored,
                        child: _content(context),
                      ),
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
  const _ReminderDetails({required this.reminder, required this.state});

  final Reminder reminder;
  final ReminderCardState state;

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
    final lines = reminder.isDose ? text.lines.take(1) : text.lines;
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
