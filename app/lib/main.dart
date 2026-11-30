import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:timezone/timezone.dart' as tz;

import 'core/calendar.dart';
import 'core/event_index.dart';
import 'core/event_edit.dart';
import 'data/account_service.dart';
import 'data/cache.dart';
import 'l10n/app_localizations.dart';
import 'platform/desktop.dart';
import 'ui/account_screen.dart';
import 'ui/calendar_screen.dart';
import 'ui/presentation.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setDesktopCloseHandler(null);
  final (font, zone) = await (desktopFont(), systemZone()).wait;
  runApp(
    EasyCalendarApp(
      font: font,
      onClose: closeDesktopWindow,
      home: _Startup(zone: zone ?? tz.UTC, timezoneUnknown: zone == null),
    ),
  );
}

class EasyCalendarApp extends StatelessWidget {
  const EasyCalendarApp({
    super.key,
    required this.home,
    this.font,
    this.locale,
    this.onClose,
  });

  final Widget home;
  final String? font;
  final Locale? locale;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    locale: locale,
    theme: calendarTheme(font),
    themeAnimationDuration: Duration.zero,
    builder: (context, child) => CallbackShortcuts(
      bindings: {
        if (onClose != null) ...{
          const SingleActivator(LogicalKeyboardKey.keyQ, control: true):
              onClose!,
          const SingleActivator(LogicalKeyboardKey.keyW, control: true):
              onClose!,
        },
      },
      child: child!,
    ),
    home: home,
  );
}

class _Startup extends StatefulWidget {
  const _Startup({required this.zone, required this.timezoneUnknown});

  final tz.Location zone;
  final bool timezoneUnknown;

  @override
  State<_Startup> createState() => _StartupState();
}

class _StartupState extends State<_Startup> {
  late Future<CalendarCache> _cache = _open();

  Future<CalendarCache> _open() async => CalendarCache.open(
    path.join(await desktopCacheDirectory(), 'calendar.sqlite'),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _cache,
    builder: (context, snapshot) {
      final l = AppLocalizations.of(context);
      if (snapshot.hasError) {
        return Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l.storageError),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: () => setState(() => _cache = _open()),
                  child: Text(l.retry),
                ),
              ],
            ),
          ),
        );
      }
      if (snapshot.data case final cache?) {
        return _CalendarRoot(
          cache: cache,
          zone: widget.zone,
          timezoneUnknown: widget.timezoneUnknown,
        );
      }
      return const Scaffold();
    },
  );
}

class _CalendarRoot extends StatefulWidget {
  const _CalendarRoot({
    required this.cache,
    required this.zone,
    required this.timezoneUnknown,
  });

  final CalendarCache cache;
  final tz.Location zone;
  final bool timezoneUnknown;

  @override
  State<_CalendarRoot> createState() => _CalendarRootState();
}

class _CalendarRootState extends State<_CalendarRoot> {
  final _http = http.Client();
  final _screen = GlobalKey<CalendarScreenState>();
  Future<void>? _activeWrite;
  Map<String, String> _preferences = {};
  late final _service = CalendarService(
    widget.cache,
    const DesktopPasswords(),
    _http,
  );
  Timer? _timer;
  Account? _account;
  EventIndex? _index;
  List<CalendarInfo> _calendars = [];
  bool _loading = true;
  bool _accountOpen = false;
  Future<void>? _runningSync;
  SyncStatus _status = SyncStatus.idle;
  CalendarError? _error;

  @override
  void initState() {
    super.initState();
    setDesktopCloseHandler(() async {
      if (!(await _screen.currentState?.flushPendingDeletes() ?? true)) {
        return false;
      }
      try {
        await _activeWrite;
      } catch (_) {
        return false;
      }
      return true;
    });
    unawaited(_load());
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => _sync());
  }

  @override
  void dispose() {
    _timer?.cancel();
    setDesktopCloseHandler(null);
    _http.close();
    unawaited(widget.cache.close());
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final account = await widget.cache.account();
      await _reload();
      if (mounted) setState(() => _account = account);
    } on Exception {
      if (mounted) setState(() => _error = CalendarError.storage);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    _sync();
  }

  Future<void> _reload() async {
    final snapshot = await widget.cache.snapshot();
    final preferences = await widget.cache.preferences();
    final index = EventIndex(snapshot, widget.zone);
    if (mounted) {
      setState(() {
        _calendars = snapshot.calendars;
        _index = index;
        _preferences = preferences;
      });
    }
  }

  Future<void> _connect(Uri url, String username, String password) async {
    final existing = _runningSync;
    if (existing != null) await existing;
    final account = await _service.connect(
      url: url,
      username: username,
      password: password,
      previous: _account,
    );
    if (!mounted) return;
    setState(() {
      _account = account;
      _error = null;
    });
    await _reload();
    _sync();
  }

  void _sync() {
    final account = _account;
    if (!mounted || account == null || _runningSync != null || _accountOpen) {
      return;
    }
    final running = _performSync(account);
    _runningSync = running;
    unawaited(running.whenComplete(() => _runningSync = null));
  }

  Future<void> _performSync(Account account) async {
    setState(() {
      _status = SyncStatus.busy;
      _error = null;
    });
    CalendarError? error;
    try {
      await _service.sync(account);
    } on CalendarError catch (failure) {
      error = failure;
    } on Exception {
      error = CalendarError.storage;
    }
    try {
      if (mounted) await _reload();
    } on Exception {
      error ??= CalendarError.storage;
    }
    if (mounted) {
      setState(() {
        _error = error;
        _status = error == null ? SyncStatus.done : SyncStatus.error;
      });
    }
  }

  Future<void> _openAccount() async {
    if (_accountOpen) return;
    _accountOpen = true;
    if (!(await _screen.currentState?.flushPendingDeletes() ?? true) ||
        !mounted) {
      _accountOpen = false;
      return;
    }
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (route) => AccountScreen(
          account: _account,
          connect: (url, username, password) async {
            await _connect(url, username, password);
            if (route.mounted) Navigator.pop(route, true);
          },
          cancel: () => Navigator.pop(route, false),
        ),
      ),
    );
    _accountOpen = false;
    if (saved == true) _sync();
  }

  Future<void> _toggle(Uri href, bool visible) async {
    try {
      await widget.cache.setVisible(href, visible);
      await _reload();
    } on Exception {
      if (mounted) setState(() => _error = CalendarError.storage);
    }
  }

  List<EventAlarm> _defaults(String key) {
    final encoded = _preferences[key];
    if (encoded == null) return [];
    try {
      final values = jsonDecode(encoded);
      if (values is! List) return [];
      return [
        for (final seconds in values.whereType<int>())
          if (seconds >= 0) EventAlarm.before(Duration(seconds: seconds)),
      ];
    } on FormatException {
      return [];
    }
  }

  Future<void> _saveDefaults(
    List<EventAlarm> timed,
    List<EventAlarm> allDay,
  ) async {
    final preferences = {
      'timedReminders': jsonEncode(
        timed.map((alarm) => alarm.before!.inSeconds).toList(),
      ),
      'allDayReminders': jsonEncode(
        allDay.map((alarm) => alarm.before!.inSeconds).toList(),
      ),
    };
    await widget.cache.setPreferences(preferences);
    if (mounted) {
      setState(() => _preferences = {..._preferences, ...preferences});
    }
  }

  Future<void> _write(Future<void> operation, {Uri? remember}) async {
    _activeWrite = operation;
    try {
      await operation;
      if (mounted && remember != null) {
        try {
          await widget.cache.setPreferences({
            'lastCalendar': remember.toString(),
          });
        } on Exception {
          if (mounted) setState(() => _error = CalendarError.storage);
        }
      }
    } finally {
      if (identical(_activeWrite, operation)) _activeWrite = null;
      if (mounted) {
        try {
          await _reload();
        } on Exception {
          if (mounted) setState(() => _error = CalendarError.storage);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    if (_loading) return const Scaffold();
    if (_index == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l.storageError),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _load, child: Text(l.retry)),
            ],
          ),
        ),
      );
    }
    final account = _account;
    if (account == null) return AccountScreen(connect: _connect);
    return CalendarScreen(
      key: _screen,
      editing: CalendarEditing(
        lastCalendar: Uri.tryParse(_preferences['lastCalendar'] ?? ''),
        defaults: (_defaults('timedReminders'), _defaults('allDayReminders')),
        saveDefaults: _saveDefaults,
        create: (draft) => _write(
          _service.write(
            account,
            widget.zone,
            (writer) => writer.create(draft),
          ),
          remember: draft.calendar,
        ),
        update: (source, patch, scope, overwrite) => _write(
          _service.write(
            account,
            widget.zone,
            (writer) => writer.edit(source, patch, scope, overwrite: overwrite),
          ),
        ),
      ),
      index: _index!,
      calendars: _calendars,
      sync: _sync,
      status: _status,
      toggleCalendar: _toggle,
      openAccount: _openAccount,
      statusDetail: _error == null ? null : calendarErrorText(l, _error!),
      notice: widget.timezoneUnknown ? l.timezoneError : null,
    );
  }
}
