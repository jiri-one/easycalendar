import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as path;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'core/calendar.dart';
import 'core/calendar_preferences.dart';
import 'core/medication_metadata.dart';
import 'core/reminder_history.dart';
import 'core/reminders.dart';
import 'data/account_service.dart';
import 'data/event_writer.dart';
import 'data/reminder_calendar.dart';
import 'data/reminder_store.dart';
import 'data/serial_queue.dart';
import 'platform/calendar_control.dart';
import 'platform/desktop.dart';
import 'platform/linux_passwords.dart';
import 'platform/reminder_desktop.dart';
import 'ui/reminder_card.dart';

Future<void> runReminderService() async {
  final (appearance, zone, directory, _) = await (
    DesktopAppearance.read(),
    systemZone(),
    desktopCacheDirectory(),
    initializeDateFormatting(),
  ).wait;
  final service = _ReminderService(directory, zone ?? tz.UTC);
  runApp(
    ReminderApp(
      desktop: appearance,
      state: service.state,
      onSurfaceChanged: service.surface,
      onPrimary: service.primary,
      onDismiss: service.dismiss,
      onSnooze: service.snooze,
      onEscape: service.escape,
      onUndo: service.undo,
    ),
  );
  await service.start();
}

const _refreshInterval = Duration(minutes: 5);
const _horizon = Duration(days: 2);
const _previewDuration = Duration(seconds: 8);
const _undoDuration = Duration(seconds: 6);

Future<List<Reminder>> _expand(
  ReminderSnapshot snapshot,
  tz.Location zone,
  DateTime from,
  DateTime until,
) => Isolate.run(() {
  zones.initializeTimeZones();
  tz.timeZoneDatabase.locations[zone.name] = zone;
  return scheduleReminders(
    snapshot.calendar,
    zone,
    from: from,
    until: until,
    addresses: snapshot.addresses,
  );
});

typedef _ReminderUndo = ({
  Map<String, ReminderMark> marks,
  MedicationDoseUndo? dose,
  bool showStrip,
});

class _ReminderService {
  _ReminderService(this.directory, this._zone)
    : state = ValueNotifier(
        ReminderCardState(now: DateTime.now(), zone: _zone),
      );

  final String directory;
  final ValueNotifier<ReminderCardState> state;
  final _http = http.Client();
  final _operations = SerialQueue();
  final _surface = SerialQueue();
  final _stopwatch = Stopwatch()..start();
  final _clock = ReminderClock();
  late final _calendar = ReminderCalendar(
    directory,
    const LinuxPasswords(),
    _http,
  );
  tz.Location _zone;
  ReminderProfile? _profile;
  String? _identity;
  String? _accountKey;
  ReminderStore? _store;
  Map<String, ReminderMark> _marks = {};
  DateTime? _lastChecked;
  DateTime? _lastCheckpoint;

  ReminderSnapshot? _snapshot;
  List<Reminder> _candidates = [];
  DateTime? _expandedAt;
  int _revision = 0;
  List<Reminder> _due = [];
  Reminder? _preview;
  _ReminderUndo? _undo;
  bool _busy = false;
  Object? _error;
  Duration? _focusUntil;
  bool _surfaceVisible = false;
  late var _maxHeight = state.value.maxHeight;
  bool _nativeFocus = false;
  bool _lookingForPreview = false;
  bool _ticking = false;

  Timer? _timer;
  Timer? _periodicRefresh;
  Timer? _undoTimer;
  Timer? _previewTimer;
  final _syncRetries = <Timer>[];
  bool _refreshRequested = false;
  bool _refreshing = false;
  bool _restartRequested = false;
  bool _quitRequested = false;
  bool _closing = false;

  Future<void> start() async {
    reminderChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'sync':
          sync();
        case 'focus':
          unawaited(focus());
        case 'viewFocus':
          _nativeFocus = call.arguments == true;
          _publish();
        case 'surfaceLimit':
          _setLimit(call.arguments as int?);
        case 'quit':
          _quitRequested = true;
          _maybeStop();
        case 'restartWhenIdle':
          _restartRequested = true;
          _maybeStop();
      }
    });
    _clock.sample(DateTime.now(), _stopwatch.elapsed);
    _timer = Timer.periodic(reminderTick, (_) => unawaited(_tick()));
    _periodicRefresh = Timer.periodic(_refreshInterval, (_) => sync());
    _armSyncRetries();
    _setLimit(await reminderChannel.invokeMethod<int>('ready'));
    sync();
  }

  CalendarPreferences get _preferences =>
      _profile?.preferences ?? const CalendarPreferences();

  bool get _focusPending => (_focusUntil ?? Duration.zero) > _stopwatch.elapsed;

  void sync() {
    if (_closing || _quitRequested) return;
    _refreshRequested = true;
    if (_refreshing) return;
    _refreshing = true;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      while (_refreshRequested && !_closing && !_quitRequested) {
        _refreshRequested = false;
        try {
          await _operations.run(_refreshOnce);
        } on Exception {
          // A profile may be unavailable while the desktop is opening its database.
        }
      }
    } finally {
      _refreshing = false;
      _maybeStop();
    }
  }

  Future<void> _refreshOnce() async {
    if (_closing) return;
    final profile = await readReminderProfile(directory);
    if (_closing) return;
    final previous = _profile;
    _profile = profile;
    if (!_preferences.remindersEnabled) {
      _quitRequested = true;
      _maybeStop();
      return;
    }

    final account = profile.account;
    if (account == null) {
      _resetSchedule();
      _identity = null;
      _publish();
      return;
    }
    final identity = reminderAccountId(account);
    final newAccount = _identity != identity;
    if (newAccount) {
      _resetSchedule();
      _publish();
    }
    if (newAccount || _accountKey != account.secretKey) {
      final folder = await _calendar.configure(account);
      _store ??= ReminderStore(path.join(folder, 'state.sqlite'));
      _identity = identity;
      _accountKey = account.secretKey;
      _marks = _store!.marks(identity);
      _lastCheckpoint = _store!.checkedAt(identity);
    }

    final metadataChanged =
        _snapshot == null ||
        !listEquals(
          previous?.calendars.map(_marker).toList(),
          profile.calendars.map(_marker).toList(),
        ) ||
        !setEquals(previous?.preferences.aliasTokens, _preferences.aliasTokens);
    if (metadataChanged) await _reloadSchedule(profile);
    _publish();
    if (_closing) return;
    var changed = true;
    try {
      changed = await _calendar.sync(account);
      _cancelSyncRetries();
    } on Exception {
      // Sync may have applied changes to other collections before one failed.
    } on CalendarError {
      // The keyring may not be ready immediately after login.
    }
    if (!_closing && changed) {
      await _reloadSchedule(profile);
    }
    if (_focusPending && !_surfaceVisible) unawaited(_findPreview());
  }

  static (Uri, String?) _marker(CalendarInfo calendar) =>
      (calendar.href, calendar.marker);

  Future<void> _reloadSchedule(ReminderProfile profile) async {
    _snapshot = await _calendar.snapshot(profile);
    await _rebuild(DateTime.now());
  }

  void _resetSchedule() {
    _revision++;
    _snapshot = null;
    _candidates = [];
    _due = [];
    _marks = {};
    _expandedAt = null;
    _lastChecked = null;
    _lastCheckpoint = null;
    _error = null;
    _clearUndo();
    _clearPreview();
  }

  Future<void> _rebuild(DateTime now) async {
    final snapshot = _snapshot;
    if (snapshot == null || _closing) return;
    final revision = ++_revision;
    final until = now.add(_horizon);
    final expanded = await _expand(
      snapshot,
      _zone,
      reminderSearchStart(now, _marks),
      until,
    );
    if (_closing || _revision != revision) return;
    _expandedAt = now;
    _candidates = expanded;
    if (_preview case final preview? when preview.trigger.isBefore(until)) {
      _preview = expanded
          .where((entry) => entry.key == preview.key)
          .firstOrNull;
    }
    _evaluate(DateTime.now());
  }

  Future<void> _tick() async {
    if (_closing || _ticking) return;
    _ticking = true;
    try {
      final now = DateTime.now();
      final jumped = _clock.sample(now, _stopwatch.elapsed);
      if (jumped) _lastChecked = null;
      final zone = await systemZone(previous: _zone) ?? tz.UTC;
      if (_closing) return;
      final changedZone = zone.name != _zone.name;
      _zone = zone;
      if (jumped) _armSyncRetries();
      if (jumped || _profile?.account == null) sync();
      final expandedAt = _expandedAt;
      if (jumped ||
          changedZone ||
          expandedAt == null ||
          now.difference(expandedAt).abs() >= const Duration(hours: 12)) {
        await _rebuild(now);
      } else {
        _evaluate(DateTime.now());
      }
    } on Exception {
      return;
    } finally {
      _ticking = false;
    }
  }

  void _armSyncRetries() {
    _cancelSyncRetries();
    for (final delay in [15, 30, 60]) {
      _syncRetries.add(Timer(Duration(seconds: delay), sync));
    }
  }

  void _cancelSyncRetries() {
    for (final retry in _syncRetries) {
      retry.cancel();
    }
    _syncRetries.clear();
  }

  void _evaluate(DateTime now, {Set<String> restore = const {}}) {
    if (_snapshot == null || _closing) return;
    final next = dueReminders(
      _candidates,
      _marks,
      zone: _zone,
      now: now,
      checkedAt: _lastChecked,
      visible: {..._due.map((entry) => entry.key), ...restore},
    );
    final newMarks = <String, ReminderMark>{};
    for (final reminder in next) {
      final mark = _marks[reminder.key];
      if (mark?.disposition != ReminderDisposition.shown) {
        newMarks[reminder.key] = ReminderMark(
          ReminderDisposition.shown,
          until: mark?.until,
        );
      }
    }
    final checkpoint = _lastCheckpoint;
    final saveCheckpoint =
        newMarks.isNotEmpty ||
        checkpoint == null ||
        now.isBefore(checkpoint) ||
        now.difference(checkpoint) >= _refreshInterval;
    if (saveCheckpoint) {
      try {
        _saveMarks(newMarks, now, checkpoint: true);
      } on Exception {
        _marks.addAll(newMarks);
      }
    }
    _lastChecked = now;
    final appearing = next.isNotEmpty && !state.value.visible;
    _due = next;
    if (next.isNotEmpty) _clearPreview();
    _publish(now);
    if ((newMarks.isNotEmpty || appearing && restore.isEmpty) &&
        _preferences.reminderSound) {
      unawaited(playReminderSound());
    }
  }

  void _saveMarks(
    Map<String, ReminderMark> changed,
    DateTime now, {
    bool checkpoint = false,
  }) {
    _store!.save(_identity!, now, changed, checkpoint: checkpoint);
    if (checkpoint) {
      _lastCheckpoint = now;
      _marks = _store!.marks(_identity!);
    } else {
      _marks.addAll(changed);
    }
  }

  void _publish([DateTime? now]) {
    if (_closing) return;
    final previous = state.value;
    final canUndo = _undo?.showStrip == true;
    if (_due.isEmpty && _preview == null && !canUndo) _error = null;
    final next = ReminderCardState(
      now: now ?? DateTime.now(),
      zone: _zone,
      preferences: _preferences,
      due: _due,
      preview: _preview,
      canUndo: canUndo,
      busy: _busy,
      error: _error,
      focused: _nativeFocus,
      maxHeight: _maxHeight,
    );
    if (previous.visible ||
        next.visible ||
        previous.preferences != next.preferences) {
      state.value = next;
    }
    if (previous.visible != next.visible) {
      // GTK suspends normal frames while the card is unmapped.
      WidgetsBinding.instance.scheduleWarmUpFrame();
    }
    _maybeStop();
  }

  void surface(bool visible, int height) {
    if (_closing) return;
    unawaited(
      _surface.run(() async {
        if (_closing || visible != state.value.visible) return;
        await reminderChannel.invokeMethod<void>('setSurface', {
          'visible': visible,
          'height': height,
        });
        _surfaceVisible = visible;
        if (!visible && _nativeFocus) {
          _nativeFocus = false;
          _publish();
        }
        if (visible && _focusPending && !_closing) {
          _focusUntil = null;
          await reminderChannel.invokeMethod<void>('focusSurface');
        }
        _maybeStop();
      }),
    );
  }

  void _setLimit(int? limit) {
    // The runner reports 0 until it knows a monitor.
    if (limit == null || limit <= 0 || limit == _maxHeight) return;
    _maxHeight = limit;
    _publish();
  }

  Future<void> focus() async {
    if (_closing || _quitRequested) return;
    if (_surfaceVisible) {
      await _surface.run(
        () => reminderChannel.invokeMethod<void>('focusSurface'),
      );
      return;
    }
    _focusUntil = _stopwatch.elapsed + _previewDuration;
    if (_undo case (marks: final marks, dose: final dose, showStrip: false)) {
      _undo = (marks: marks, dose: dose, showStrip: true);
      _publish();
      return;
    }
    if (_due.isNotEmpty) return;
    await _findPreview();
  }

  Reminder? _next(List<Reminder> candidates, DateTime now) {
    Reminder? next;
    DateTime? nextTime;
    for (final reminder in candidates) {
      final mark = _marks[reminder.key];
      if (mark?.disposition == ReminderDisposition.dismissed) continue;
      final at = mark?.until ?? reminder.trigger;
      if (!at.isAfter(now) || nextTime != null && !at.isBefore(nextTime)) {
        continue;
      }
      next = reminder;
      nextTime = at;
    }
    return next;
  }

  Future<void> _findPreview() async {
    if (_closing ||
        _lookingForPreview ||
        _due.isNotEmpty ||
        _surfaceVisible ||
        !_focusPending) {
      return;
    }
    final snapshot = _snapshot;
    if (snapshot == null) return;
    _lookingForPreview = true;
    final revision = _revision;
    try {
      final now = DateTime.now();
      var upcoming = _next(_candidates, now);
      var from = _expandedAt?.add(_horizon) ?? now;
      for (final span in const [Duration(days: 366), Duration(days: 3660)]) {
        if (upcoming != null || !_focusPending) break;
        final until = now.add(span);
        final farther = await _expand(snapshot, _zone, from, until);
        if (_closing ||
            _due.isNotEmpty ||
            _revision != revision ||
            !_focusPending) {
          return;
        }
        upcoming = _next(farther, DateTime.now());
        from = until;
      }
      if (upcoming == null) {
        _focusUntil = null;
        return;
      }
      _preview = upcoming;
      _previewTimer?.cancel();
      _previewTimer = Timer(_previewDuration, () {
        _clearPreview();
        _publish();
      });
      _publish();
    } on Exception {
      _focusUntil = null;
    } finally {
      _lookingForPreview = false;
      if (_revision != revision && _focusPending) unawaited(_findPreview());
    }
  }

  void _clearPreview() {
    _preview = null;
    _previewTimer?.cancel();
    _previewTimer = null;
  }

  void _clearUndo() {
    _undo = null;
    _undoTimer?.cancel();
    _undoTimer = null;
  }

  void _offerUndo(
    Map<String, ReminderMark> marks, {
    MedicationDoseUndo? dose,
    bool showStrip = true,
  }) {
    _clearUndo();
    _undo = (marks: marks, dose: dose, showStrip: showStrip);
    if (!_busy) _armUndoTimer();
  }

  void _armUndoTimer() {
    _undoTimer = Timer(_undoDuration, () {
      _clearUndo();
      _publish();
    });
  }

  void primary(Reminder reminder) {
    if (!reminder.isDose) {
      dismiss(reminder);
      return;
    }
    if (!_isActive(reminder)) return;
    _doseAction((account) async {
      final current = _due
          .where((entry) => entry.key == reminder.key)
          .firstOrNull;
      final source = current?.event.source;
      if (source == null) return;
      final dose = await _calendar.write(
        account,
        _zone,
        (writer) => writer.setMedicationDoseTaken(source, true),
      );
      if (dose != null) _offerUndo({}, dose: dose);
    });
  }

  bool _isActive(Reminder reminder) =>
      !_busy &&
      !_closing &&
      !_quitRequested &&
      _due.any((entry) => entry.key == reminder.key);

  void dismiss(Reminder reminder) {
    if (_isActive(reminder)) _apply([reminder], ReminderMark.dismissed);
  }

  void snooze(Reminder reminder, Duration duration) {
    if (!_isActive(reminder)) return;
    final until = DateTime.now().add(duration);
    _apply([reminder], ReminderMark(ReminderDisposition.snoozed, until: until));
  }

  void escape() {
    if (_busy || _closing || _quitRequested) return;
    _focusUntil = null;
    if (_preview != null) {
      _clearPreview();
      _publish();
    } else if (_due.isNotEmpty) {
      final until = DateTime.now().add(const Duration(minutes: 5));
      _apply(
        _due,
        ReminderMark(ReminderDisposition.snoozed, until: until),
        showStrip: false,
      );
    } else {
      _clearUndo();
      _publish();
    }
  }

  void _apply(
    List<Reminder> reminders,
    ReminderMark mark, {
    bool showStrip = true,
  }) {
    final now = DateTime.now();
    try {
      final previous = {
        for (final reminder in reminders)
          reminder.key: _marks[reminder.key] ?? ReminderMark.shown,
      };
      _saveMarks({for (final key in previous.keys) key: mark}, now);
      _error = null;
      _offerUndo(previous, showStrip: showStrip);
      _evaluate(now);
    } on Exception catch (error) {
      _error = error;
      _publish();
    }
  }

  void undo() {
    final undo = _undo;
    if (undo == null || _busy || _closing || _quitRequested) return;
    if (undo.dose case final dose?) {
      _undoTimer?.cancel();
      _undoTimer = null;
      _doseAction((account) async {
        await _calendar.write(
          account,
          _zone,
          (writer) => writer.undoMedicationDose(dose),
        );
        _clearUndo();
      });
      return;
    }
    try {
      final now = DateTime.now();
      _saveMarks(undo.marks, now);
      _clearUndo();
      _error = null;
      _evaluate(now, restore: undo.marks.keys.toSet());
    } on Exception catch (error) {
      _error = error;
      _publish();
    }
  }

  void _doseAction(Future<void> Function(Account) change) {
    _busy = true;
    _error = null;
    _publish();
    unawaited(
      _operations.run(() async {
        ReminderProfile? profile;
        try {
          profile = await readReminderProfile(directory);
          final account = profile.account;
          if (account == null ||
              reminderAccountId(account) != _identity ||
              !profile.preferences.remindersEnabled) {
            sync();
            return;
          }
          await change(account);
        } catch (error) {
          _error = error;
        } finally {
          if (profile?.account case final account?
              when reminderAccountId(account) == _identity) {
            try {
              await _reloadSchedule(profile!);
            } on Exception catch (error) {
              _error ??= error;
            }
            unawaited(notifyCalendarWindow());
            if (_error != null && _error is! MedicationDoseProblem) sync();
          }
          _busy = false;
          if (_undo != null && _undoTimer == null) _armUndoTimer();
          _publish();
        }
      }),
    );
  }

  void _maybeStop() {
    if (_closing || _busy) return;
    final idle =
        !_surfaceVisible && _due.isEmpty && _preview == null && _undo == null;
    if (!_quitRequested && (!_restartRequested || !idle)) return;
    _closing = true;
    _timer?.cancel();
    _periodicRefresh?.cancel();
    _cancelSyncRetries();
    _clearPreview();
    _clearUndo();
    _http.close();
    unawaited(
      _operations.run(() async {
        try {
          await Future.wait<void>([
            Future<void>.sync(() => _store?.close()),
            _calendar.close(),
          ]);
        } finally {
          try {
            await reminderChannel.invokeMethod<void>('quit', !_quitRequested);
          } on Exception {
            exit(1);
          }
        }
      }),
    );
  }
}
