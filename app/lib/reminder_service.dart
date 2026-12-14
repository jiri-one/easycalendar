import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  final service = ReminderService(directory, zone ?? tz.UTC);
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
const _defaultUndoDuration = Duration(seconds: 6);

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

typedef _GateWaiter = ({bool exclusive, Completer<void> ready});

/// Serializes exclusive operations (sync, shutdown) against shared dose writes,
/// while allowing dose writes on distinct resources to run concurrently.
class _OperationGate {
  bool _exclusiveActive = false;
  int _sharedActive = 0;
  final _waiters = Queue<_GateWaiter>();
  final _byHref = <Uri, ({SerialQueue queue, int count})>{};

  Future<T> runExclusive<T>(Future<T> Function() operation) async {
    await _acquire(exclusive: true);
    try {
      return await operation();
    } finally {
      _release(exclusive: true);
    }
  }

  Future<T> runShared<T>(Uri href, Future<T> Function() operation) {
    final existing = _byHref[href];
    final queue = existing?.queue ?? SerialQueue();
    _byHref[href] = (queue: queue, count: (existing?.count ?? 0) + 1);
    return queue.run(() async {
      try {
        await _acquire(exclusive: false);
        try {
          return await operation();
        } finally {
          _release(exclusive: false);
        }
      } finally {
        final remaining = (_byHref[href]?.count ?? 1) - 1;
        if (remaining <= 0) {
          _byHref.remove(href);
        } else {
          _byHref[href] = (queue: queue, count: remaining);
        }
      }
    });
  }

  Future<void> _acquire({required bool exclusive}) {
    final canRun = exclusive
        ? !_exclusiveActive && _sharedActive == 0 && _waiters.isEmpty
        : !_exclusiveActive && _waiters.isEmpty;
    if (canRun) {
      if (exclusive) {
        _exclusiveActive = true;
      } else {
        _sharedActive++;
      }
      return Future.value();
    }
    final waiter = (exclusive: exclusive, ready: Completer<void>());
    _waiters.addLast(waiter);
    return waiter.ready.future;
  }

  void _release({required bool exclusive}) {
    if (exclusive) {
      _exclusiveActive = false;
    } else {
      _sharedActive--;
    }
    _drain();
  }

  void _drain() {
    while (_waiters.isNotEmpty) {
      final next = _waiters.first;
      if (next.exclusive) {
        if (_exclusiveActive || _sharedActive > 0) return;
        _waiters.removeFirst();
        _exclusiveActive = true;
        next.ready.complete();
        return;
      }
      if (_exclusiveActive) return;
      _waiters.removeFirst();
      _sharedActive++;
      next.ready.complete();
    }
  }
}

enum _DoseStatus { queued, saving, saved, undoing, done }

class _PendingDose {
  _PendingDose(this.reminder, this.identity);

  final Reminder reminder;
  final String identity;
  _DoseStatus status = _DoseStatus.queued;
  MedicationDoseUndo? undoResult;
}

typedef _ReminderUndo = ({
  Map<String, ReminderMark> marks,
  _PendingDose? dose,
  bool showStrip,
});

class ReminderService {
  ReminderService(
    this.directory,
    this._zone, {
    Future<ReminderProfile> Function(String directory)? readProfile,
    ReminderCalendar? calendar,
    Future<List<Reminder>> Function(
      ReminderSnapshot snapshot,
      tz.Location zone,
      DateTime from,
      DateTime until,
    )?
    expand,
    Future<void> Function()? playSound,
    Future<void> Function()? notifyWindow,
    Future<tz.Location?> Function({tz.Location? previous})? readZone,
    DateTime Function()? now,
    this.undoDuration = _defaultUndoDuration,
    Future<T?> Function<T>(String method, [Object? arguments])? invokeChannel,
    void Function(Future<dynamic> Function(MethodCall call)? handler)?
    setChannelHandler,
    VoidCallback? scheduleWarmUpFrame,
    this.startTimers = true,
  }) : _readProfile = readProfile ?? readReminderProfile,
       _expandReminders = expand ?? _expand,
       _playSound = playSound ?? playReminderSound,
       _notifyWindow = notifyWindow ?? notifyCalendarWindow,
       _readZone = readZone ?? systemZone,
       _now = now ?? DateTime.now,
       _invokeChannel = invokeChannel ?? reminderChannel.invokeMethod,
       _setChannelHandler =
           setChannelHandler ?? reminderChannel.setMethodCallHandler,
       _scheduleWarmUpFrame =
           scheduleWarmUpFrame ??
           (() => WidgetsBinding.instance.scheduleWarmUpFrame()),
       _http = calendar == null ? http.Client() : null,
       state = ValueNotifier(
         ReminderCardState(now: (now ?? DateTime.now)(), zone: _zone),
       ) {
    _calendar =
        calendar ??
        ReminderCalendar(directory, const LinuxPasswords(), _http!, now: _now);
  }

  final String directory;
  final ValueNotifier<ReminderCardState> state;
  final Future<ReminderProfile> Function(String directory) _readProfile;
  final Future<List<Reminder>> Function(
    ReminderSnapshot snapshot,
    tz.Location zone,
    DateTime from,
    DateTime until,
  )
  _expandReminders;
  final Future<void> Function() _playSound;
  final Future<void> Function() _notifyWindow;
  final Future<tz.Location?> Function({tz.Location? previous}) _readZone;
  final DateTime Function() _now;
  final Duration undoDuration;
  final Future<T?> Function<T>(String method, [Object? arguments])
  _invokeChannel;
  final void Function(Future<dynamic> Function(MethodCall call)? handler)
  _setChannelHandler;
  final VoidCallback _scheduleWarmUpFrame;
  final bool startTimers;
  final http.Client? _http;
  final _gate = _OperationGate();
  final _surface = SerialQueue();
  final _stopwatch = Stopwatch()..start();
  final _clock = ReminderClock();
  late final ReminderCalendar _calendar;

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
  int _snapshotSeq = 0;
  int _snapshotEpoch = 0;
  int _revision = 0;
  int _writeEpoch = 0;
  List<Reminder> _due = [];
  Reminder? _preview;
  _ReminderUndo? _undo;
  final _inFlightTaken = <String, _PendingDose>{};
  final _committedTaken = <String, int>{};
  final _activeJobs = <_PendingDose>{};
  final _pendingRestore = <String>{};
  bool _savingDismissed = false;
  bool _deferredReload = false;
  bool _reloadRequested = false;
  bool _reloadRunning = false;
  Future<void> _reloadDone = Future.value();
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

  @visibleForTesting
  Future<void> tick() => _tick();

  @visibleForTesting
  bool get hasActiveWork =>
      _activeJobs.isNotEmpty || _reloadRunning || _refreshing;

  Future<void> start() async {
    _setChannelHandler((call) async {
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
    _clock.sample(_now(), _stopwatch.elapsed);
    if (startTimers) {
      _timer = Timer.periodic(reminderTick, (_) => unawaited(_tick()));
      _periodicRefresh = Timer.periodic(_refreshInterval, (_) => sync());
      _armSyncRetries();
    }
    _setLimit(await _invokeChannel<int>('ready'));
    sync();
  }

  CalendarPreferences get _preferences =>
      _profile?.preferences ?? const CalendarPreferences();

  bool get _focusPending => (_focusUntil ?? Duration.zero) > _stopwatch.elapsed;

  bool _isSuppressed(Reminder reminder) =>
      _inFlightTaken.containsKey(reminder.occurrence) ||
      _committedTaken.containsKey(reminder.occurrence);

  List<Reminder> _activeCandidates(List<Reminder> candidates) =>
      _inFlightTaken.isEmpty && _committedTaken.isEmpty
      ? candidates
      : [
          for (final reminder in candidates)
            if (!_isSuppressed(reminder)) reminder,
        ];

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
          await _gate.runExclusive(_refreshOnce);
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
    if (_closing || _quitRequested) return;
    final profile = await _readProfile(directory);
    if (_closing || _quitRequested) return;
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

  Future<void> _reloadSchedule(
    ReminderProfile profile, {
    Set<String> restore = const {},
  }) async {
    final account = profile.account;
    if (_closing ||
        account == null ||
        reminderAccountId(account) != _identity) {
      return;
    }
    final seq = ++_snapshotSeq;
    final epoch = _writeEpoch;
    final snapshot = await _calendar.snapshot(profile);
    if (_closing || reminderAccountId(account) != _identity) return;
    _pendingRestore.addAll(restore);
    if (_snapshotSeq != seq) return;
    _snapshot = snapshot;
    _snapshotEpoch = epoch;
    await _rebuild(_now());
  }

  void _requestReload() {
    if (_closing || _quitRequested) return;
    _reloadRequested = true;
    if (_reloadRunning) return;
    _reloadRunning = true;
    _reloadDone = _drainReloads();
    unawaited(_reloadDone);
  }

  Future<void> _drainReloads() async {
    try {
      while (_reloadRequested && !_closing && !_quitRequested) {
        _reloadRequested = false;
        final profile = _profile;
        if (profile == null) break;
        try {
          await _reloadSchedule(profile);
        } on Exception catch (error) {
          _error ??= error;
          _publish();
        }
      }
    } finally {
      _reloadRunning = false;
      _maybeStop();
    }
  }

  void _resetSchedule() {
    _snapshotSeq++;
    _snapshotEpoch = 0;
    _revision++;
    _snapshot = null;
    _candidates = [];
    _due = [];
    _marks = {};
    _inFlightTaken.clear();
    _committedTaken.clear();
    _pendingRestore.clear();
    _savingDismissed = false;
    _deferredReload = false;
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
    final epoch = _snapshotEpoch;
    final until = now.add(_horizon);
    final expanded = await _expandReminders(
      snapshot,
      _zone,
      reminderSearchStart(now, _marks),
      until,
    );
    if (_closing || _revision != revision) return;
    _committedTaken.removeWhere((_, entryEpoch) => entryEpoch <= epoch);
    _expandedAt = now;
    _candidates = expanded;
    if (_preview case final preview? when preview.trigger.isBefore(until)) {
      _preview = _activeCandidates(expanded)
          .where((entry) => entry.key == preview.key)
          .firstOrNull;
    }
    final restore = {..._pendingRestore};
    _pendingRestore.clear();
    _evaluate(_now(), restore: restore);
  }

  Future<void> _tick() async {
    if (_closing || _ticking) return;
    _ticking = true;
    try {
      final now = _now();
      final jumped = _clock.sample(now, _stopwatch.elapsed);
      if (jumped) _lastChecked = null;
      final zone = await _readZone(previous: _zone) ?? tz.UTC;
      if (_closing) return;
      final changedZone = zone.name != _zone.name;
      _zone = zone;
      if (jumped && startTimers) _armSyncRetries();
      if (jumped || _profile?.account == null) sync();
      final expandedAt = _expandedAt;
      if (jumped ||
          changedZone ||
          expandedAt == null ||
          now.difference(expandedAt).abs() >= const Duration(hours: 12)) {
        await _rebuild(now);
      } else {
        _evaluate(_now());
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
      _activeCandidates(_candidates),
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
      unawaited(_playSound());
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
    final undoing = canUndo && _undo?.dose?.status == _DoseStatus.undoing;
    final saving = _activeJobs.isNotEmpty && !_savingDismissed;
    if (_due.isEmpty && _preview == null && !canUndo && !saving) _error = null;
    final next = ReminderCardState(
      now: now ?? _now(),
      zone: _zone,
      preferences: _preferences,
      due: _due,
      preview: _preview,
      canUndo: canUndo,
      saving: saving,
      undoing: undoing,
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
      _scheduleWarmUpFrame();
    }
    _maybeStop();
  }

  void surface(bool visible, int height) {
    if (_closing) return;
    unawaited(
      _surface.run(() async {
        if (_closing || visible != state.value.visible) return;
        await _invokeChannel<void>('setSurface', {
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
          await _invokeChannel<void>('focusSurface');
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
      await _surface.run(() => _invokeChannel<void>('focusSurface'));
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
      final now = _now();
      var upcoming = nextReminder(
        _activeCandidates(_candidates),
        _marks,
        zone: _zone,
        now: now,
      );
      var from = _expandedAt?.add(_horizon) ?? now;
      for (final span in const [Duration(days: 366), Duration(days: 3660)]) {
        if (upcoming != null || !_focusPending) break;
        final until = now.add(span);
        final farther = await _expandReminders(snapshot, _zone, from, until);
        if (_closing ||
            _due.isNotEmpty ||
            _revision != revision ||
            !_focusPending) {
          return;
        }
        upcoming = nextReminder(
          _activeCandidates(farther),
          _marks,
          zone: _zone,
          now: _now(),
        );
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

  void _offerUndo({
    Map<String, ReminderMark> marks = const {},
    _PendingDose? dose,
    bool showStrip = true,
  }) {
    _clearUndo();
    _undo = (marks: marks, dose: dose, showStrip: showStrip);
    if (dose == null || dose.status == _DoseStatus.saved) _armUndoTimer();
  }

  void _armUndoTimer() {
    _undoTimer?.cancel();
    _undoTimer = Timer(undoDuration, () {
      _clearUndo();
      _publish();
    });
  }

  void primary(Reminder reminder) {
    if (!reminder.isDose) {
      dismiss(reminder);
      return;
    }
    if (_closing || _quitRequested) return;
    final current = _due
        .where((entry) => entry.key == reminder.key)
        .firstOrNull;
    final identity = _identity;
    if (current?.event.source == null || identity == null) return;
    final job = _PendingDose(current!, identity);
    _inFlightTaken[current.occurrence] = job;
    _activeJobs.add(job);
    _error = null;
    _savingDismissed = false;
    _offerUndo(dose: job);
    _evaluate(_now());
    unawaited(_runDoseSave(job));
  }

  bool _isActive(Reminder reminder) =>
      !_closing &&
      !_quitRequested &&
      _due.any((entry) => entry.key == reminder.key);

  void dismiss(Reminder reminder) {
    if (_isActive(reminder)) _apply([reminder], ReminderMark.dismissed);
  }

  void snooze(Reminder reminder, Duration duration) {
    if (!_isActive(reminder)) return;
    final until = _now().add(duration);
    _apply([reminder], ReminderMark(ReminderDisposition.snoozed, until: until));
  }

  void escape() {
    if (_closing || _quitRequested) return;
    _focusUntil = null;
    if (_preview != null) {
      _clearPreview();
      _publish();
    } else if (_due.isNotEmpty) {
      _savingDismissed = true;
      final until = _now().add(const Duration(minutes: 5));
      _apply(
        _due,
        ReminderMark(ReminderDisposition.snoozed, until: until),
        showStrip: false,
      );
    } else {
      _savingDismissed = true;
      _clearUndo();
      _publish();
    }
  }

  void _apply(
    List<Reminder> reminders,
    ReminderMark mark, {
    bool showStrip = true,
  }) {
    final now = _now();
    try {
      final previous = {
        for (final reminder in reminders)
          reminder.key: _marks[reminder.key] ?? ReminderMark.shown,
      };
      _saveMarks({for (final key in previous.keys) key: mark}, now);
      _error = null;
      _offerUndo(marks: previous, showStrip: showStrip);
      _evaluate(now);
    } on Exception catch (error) {
      _error = error;
      _publish();
    }
  }

  void undo() {
    final current = _undo;
    if (current == null || _closing || _quitRequested) return;
    if (current.dose case final job?) {
      if (job.status == _DoseStatus.undoing || job.status == _DoseStatus.done) {
        return;
      }
      _undoTimer?.cancel();
      _undoTimer = null;
      _error = null;
      _savingDismissed = false;
      if (job.status == _DoseStatus.queued) {
        _abandonDose(job);
        _activeJobs.remove(job);
        _evaluate(_now(), restore: {job.reminder.key});
        return;
      }
      if (job.status == _DoseStatus.saving) {
        job.status = _DoseStatus.undoing;
        _publish();
        return;
      }
      job.status = _DoseStatus.undoing;
      _activeJobs.add(job);
      _publish();
      unawaited(_runDoseUndo(job));
      return;
    }
    try {
      final now = _now();
      _saveMarks(current.marks, now);
      _clearUndo();
      _error = null;
      _savingDismissed = false;
      _evaluate(now, restore: current.marks.keys.toSet());
    } on Exception catch (error) {
      _error = error;
      _publish();
    }
  }

  void _clearInFlight(_PendingDose job) {
    if (identical(_inFlightTaken[job.reminder.occurrence], job)) {
      _inFlightTaken.remove(job.reminder.occurrence);
    }
  }

  void _abandonDose(_PendingDose job) {
    job.status = _DoseStatus.done;
    _clearInFlight(job);
    if (_undo?.dose == job) _clearUndo();
  }

  void _finishDoseJob(_PendingDose job) {
    _activeJobs.remove(job);
    if (_activeJobs.isEmpty && _deferredReload) {
      _deferredReload = false;
      _requestReload();
    }
    _publish();
  }

  Future<(ReminderProfile, Account)?> _doseProfile(_PendingDose job) async {
    final profile = await _readProfile(directory);
    final account = profile.account;
    if (account == null ||
        reminderAccountId(account) != job.identity ||
        !profile.preferences.remindersEnabled) {
      return null;
    }
    return (profile, account);
  }

  Future<void> _runDoseSave(_PendingDose job) async {
    final source = job.reminder.event.source!;
    try {
      await _gate.runShared(source.resource.href, () async {
        if (job.status == _DoseStatus.done ||
            _closing ||
            _identity != job.identity) {
          return;
        }
        job.status = _DoseStatus.saving;
        ReminderProfile? profile;
        try {
          final loaded = await _doseProfile(job);
          if (loaded == null) {
            _abandonDose(job);
            sync();
            return;
          }
          final (loadedProfile, account) = loaded;
          profile = loadedProfile;
          if (job.status == _DoseStatus.undoing) {
            _abandonDose(job);
            _evaluate(_now(), restore: {job.reminder.key});
            return;
          }
          final undo = await _calendar.write(
            account,
            _zone,
            (writer) => writer.setMedicationDoseTaken(source, true),
          );
          if (_closing || _identity != job.identity) return;
          _committedTaken[job.reminder.occurrence] = ++_writeEpoch;
          _clearInFlight(job);
          if (undo == null) {
            unawaited(_notifyWindow());
            job.status = _DoseStatus.done;
            if (_undo?.dose == job) _clearUndo();
            _deferredReload = true;
            return;
          }
          job.undoResult = undo;
          if (job.status == _DoseStatus.undoing) {
            await _performDoseUndo(job, account, profile);
            return;
          }
          unawaited(_notifyWindow());
          job.status = _DoseStatus.saved;
          _deferredReload = true;
          if (_undo?.dose == job && _undoTimer == null) _armUndoTimer();
        } catch (error) {
          if (_closing || _identity != job.identity) return;
          final undoRequested = job.status == _DoseStatus.undoing;
          job.status = _DoseStatus.done;
          if (_undo?.dose == job) _clearUndo();
          final cacheUpdated =
              (error is ResourceConflict || error is EventMissing) &&
              profile != null;
          _clearInFlight(job);
          final uncertain = error is PartialCalendarWrite;
          if (uncertain) unawaited(_notifyWindow());
          if (error is! MedicationDoseProblem &&
              (!undoRequested || uncertain || cacheUpdated)) {
            sync();
          }
          if (cacheUpdated) {
            final epoch = ++_writeEpoch;
            _committedTaken[job.reminder.occurrence] = epoch;
            try {
              await _reloadSchedule(profile, restore: {job.reminder.key});
            } on Exception catch (reloadError) {
              if (_committedTaken[job.reminder.occurrence] == epoch) {
                _committedTaken.remove(job.reminder.occurrence);
              }
              if (!undoRequested) {
                _error = error;
                _savingDismissed = false;
              } else {
                _error ??= reloadError;
              }
              _evaluate(_now(), restore: {job.reminder.key});
              return;
            }
            if (!undoRequested &&
                _due.any(
                  (entry) => entry.occurrence == job.reminder.occurrence,
                )) {
              _error = error;
              _savingDismissed = false;
            }
          } else {
            if (!undoRequested || uncertain) {
              _error = error;
              _savingDismissed = false;
            }
            _evaluate(_now(), restore: {job.reminder.key});
          }
        }
      });
    } finally {
      _finishDoseJob(job);
    }
  }

  Future<void> _runDoseUndo(_PendingDose job) async {
    final source = job.reminder.event.source!;
    try {
      await _gate.runShared(source.resource.href, () async {
        if (_closing || _identity != job.identity) return;
        final (ReminderProfile, Account)? loaded;
        try {
          loaded = await _doseProfile(job);
        } catch (error) {
          if (_closing || _identity != job.identity) return;
          _failDoseUndo(job, error);
          return;
        }
        if (loaded == null) {
          if (_undo?.dose == job) _clearUndo();
          sync();
          return;
        }
        await _performDoseUndo(job, loaded.$2, loaded.$1);
      });
    } finally {
      _finishDoseJob(job);
    }
  }

  Future<void> _performDoseUndo(
    _PendingDose job,
    Account account,
    ReminderProfile profile,
  ) async {
    job.status = _DoseStatus.undoing;
    try {
      await _calendar.write(
        account,
        _zone,
        (writer) => writer.undoMedicationDose(job.undoResult!),
      );
      if (_closing || _identity != job.identity) return;
      job.status = _DoseStatus.done;
      _committedTaken.remove(job.reminder.occurrence);
      _clearInFlight(job);
      if (_undo?.dose == job) _clearUndo();
      unawaited(_notifyWindow());
      try {
        await _reloadSchedule(profile, restore: {job.reminder.key});
      } on Exception catch (error) {
        _error ??= error;
      }
    } catch (error) {
      if (_closing || _identity != job.identity) return;
      _failDoseUndo(job, error, reload: true);
    }
  }

  void _failDoseUndo(_PendingDose job, Object error, {bool reload = false}) {
    job.status = _DoseStatus.saved;
    _error = error;
    _savingDismissed = false;
    _clearPreview();
    if (error is PartialCalendarWrite) unawaited(_notifyWindow());
    if (error is! MedicationDoseProblem) sync();
    if (_undo?.dose == job && _undo!.showStrip) {
      if (_undoTimer == null) _armUndoTimer();
    } else {
      _offerUndo(dose: job);
    }
    if (reload) _deferredReload = true;
  }

  void _maybeStop() {
    if (_closing || _activeJobs.isNotEmpty) return;
    final idle =
        !_surfaceVisible &&
        _due.isEmpty &&
        _preview == null &&
        _undo == null &&
        !_reloadRunning;
    if (!_quitRequested && (!_restartRequested || !idle)) return;
    _closing = true;
    _timer?.cancel();
    _periodicRefresh?.cancel();
    _cancelSyncRetries();
    _clearPreview();
    _clearUndo();
    _http?.close();
    unawaited(
      _gate.runExclusive(() async {
        try {
          await _reloadDone;
          await Future.wait<void>([
            Future<void>.sync(() => _store?.close()),
            _calendar.close(),
          ]);
        } finally {
          try {
            await _invokeChannel<void>('quit', !_quitRequested);
          } on Exception {
            exit(1);
          }
        }
      }),
    );
  }
}
