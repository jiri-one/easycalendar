import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:timezone/timezone.dart' as tz;

import 'core/calendar.dart';
import 'core/event_index.dart';
import 'data/account_service.dart';
import 'data/cache.dart';
import 'l10n/app_localizations.dart';
import 'platform/desktop.dart';
import 'ui/account_screen.dart';
import 'ui/calendar_screen.dart';
import 'ui/presentation.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
    unawaited(_load());
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => _sync());
  }

  @override
  void dispose() {
    _timer?.cancel();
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
    final index = EventIndex(snapshot, widget.zone);
    if (mounted) {
      setState(() {
        _calendars = snapshot.calendars;
        _index = index;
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
    if (_account == null) return AccountScreen(connect: _connect);
    return CalendarScreen(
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
