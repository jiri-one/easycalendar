import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as path;
import 'package:timezone/timezone.dart' as tz;

import 'core/calendar.dart';
import 'core/calendar_file.dart';
import 'core/calendar_preferences.dart';
import 'core/event_index.dart';
import 'core/event_edit.dart';
import 'core/icalendar.dart';
import 'core/invitation.dart';
import 'data/account_service.dart';
import 'data/cache.dart';
import 'data/reply_mail.dart';
import 'l10n/app_localizations.dart';
import 'platform/desktop.dart';
import 'ui/account_screen.dart';
import 'ui/calendar_screen.dart';
import 'ui/calendar_display.dart';
import 'ui/presentation.dart';
import 'ui/invitation_dialog.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  setDesktopHandlers();
  final (desktop, zone, _) = await (
    DesktopAppearance.read(),
    systemZone(),
    initializeDateFormatting(),
  ).wait;
  final preferences = _StoredPreferences();
  runApp(
    EasyCalendarApp(
      desktop: desktop,
      preferences: preferences,
      savePreferences: preferences.save,
      onClose: closeDesktopWindow,
      home: _Startup(
        zone: zone ?? tz.UTC,
        timezoneUnknown: zone == null,
        preferences: preferences,
      ),
    ),
  );
}

class EasyCalendarApp extends StatelessWidget {
  const EasyCalendarApp({
    super.key,
    required this.home,
    this.font,
    this.desktop = const DesktopAppearance(),
    this.preferences,
    this.savePreferences,
    this.locale,
    this.onClose,
  });

  final Widget home;
  final String? font;
  final DesktopAppearance desktop;
  final ValueNotifier<CalendarPreferences>? preferences;
  final Future<void> Function(Map<String, String>)? savePreferences;
  final Locale? locale;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final preferences = this.preferences;
    if (preferences == null) return _app(const CalendarPreferences());
    return ValueListenableBuilder(
      valueListenable: preferences,
      builder: (_, value, _) => _app(value),
    );
  }

  Widget _app(CalendarPreferences preferences) {
    final language = switch (preferences.language) {
      CalendarLanguage.cs => const Locale('cs'),
      CalendarLanguage.en => const Locale('en'),
      CalendarLanguage.system =>
        locale ??
            switch (desktop.messages
                ?.split(RegExp(r'[-_.@]'))
                .first
                .toLowerCase()) {
              'cs' => const Locale('cs'),
              null => null,
              _ => const Locale('en'),
            },
    };
    final family = preferences.fontFamily;
    final points = family == null ? desktop.points : preferences.fontPoints;
    final factor = points * (96 / 72) / 14 * desktop.textScale;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      locale: language,
      theme: calendarTheme(
        family ?? font ?? desktop.family,
        controlScale: factor < 1 ? 1 : factor,
      ),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => CalendarDisplay(
        desktop: desktop,
        preferences: preferences,
        save: savePreferences,
        child: MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(factor)),
          child: CallbackShortcuts(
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
        ),
      ),
      home: home,
    );
  }
}

class _StoredPreferences extends ValueNotifier<CalendarPreferences> {
  _StoredPreferences() : super(const CalendarPreferences());

  CalendarCache? cache;

  Future<void> load() async =>
      value = CalendarPreferences(await cache!.preferences());

  Future<void> save(Map<String, String> changes) async {
    await cache!.setPreferences(changes);
    value = CalendarPreferences({...value.values, ...changes});
  }
}

class _Startup extends StatefulWidget {
  const _Startup({
    required this.zone,
    required this.timezoneUnknown,
    required this.preferences,
  });

  final tz.Location zone;
  final bool timezoneUnknown;
  final _StoredPreferences preferences;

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
          preferences: widget.preferences,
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
    required this.preferences,
    required this.zone,
    required this.timezoneUnknown,
  });

  final CalendarCache cache;
  final tz.Location zone;
  final bool timezoneUnknown;
  final _StoredPreferences preferences;

  @override
  State<_CalendarRoot> createState() => _CalendarRootState();
}

class _CalendarRootState extends State<_CalendarRoot> {
  final _http = http.Client();
  final _screen = GlobalKey<CalendarScreenState>();
  Future<void>? _activeWrite;
  Map<String, String> get _preferences => widget.preferences.value.values;
  late final _service = CalendarService(
    widget.cache,
    const DesktopPasswords(),
    _http,
  );
  Timer? _timer;
  Account? _account;
  Set<String> _principalAddresses = {};
  Future<void>? _addressLookup;
  bool _receivingFiles = false;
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
    widget.preferences.cache = widget.cache;
    setDesktopHandlers(
      prepare: () async {
        if (!(await _screen.currentState?.flushPendingDeletes() ?? true)) {
          return false;
        }
        try {
          await _activeWrite;
        } catch (_) {
          return false;
        }
        return true;
      },
      open: () => unawaited(_receiveFiles()),
      drop: (file) {
        unawaited(_screen.currentState?.importCalendar(file));
      },
    );
    unawaited(_load());
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => _sync());
  }

  @override
  void dispose() {
    _timer?.cancel();
    setDesktopHandlers();
    _http.close();
    unawaited(widget.cache.close());
    super.dispose();
  }

  Future<void> _receiveFiles() async {
    if (_receivingFiles || _screen.currentState == null) return;
    _receivingFiles = true;
    try {
      while (mounted && _screen.currentState != null) {
        final files = await takeCalendarFiles();
        if (files.isEmpty) return;
        for (final file in files) {
          await _screen.currentState?.importCalendar(file);
        }
      }
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    } finally {
      _receivingFiles = false;
    }
  }

  Future<void> _loadAddresses(Account account) async {
    try {
      final addresses = await _service.calendarAddresses(account);
      if (mounted &&
          _account == account &&
          !setEquals(addresses, _principalAddresses)) {
        setState(() => _principalAddresses = addresses);
      }
    } catch (_) {}
  }

  Future<bool> _deliverReply(
    ReplyDelivery delivery,
    String recipient,
    String subject,
    String body,
    String reply,
  ) async {
    switch (delivery) {
      case ReplyDelivery.ask:
        return false;
      case ReplyDelivery.smtp:
        final settings = SmtpSettings(_preferences);
        final password = settings.username.isEmpty
            ? null
            : await const DesktopPasswords().read('reply-smtp');
        await sendReply(
          settings,
          password,
          ReplyMail(
            sender: settings.sender,
            recipient: recipient,
            subject: subject,
            body: body,
            reply: reply,
          ),
        );
        return true;
      case ReplyDelivery.file:
        final filename = await chooseCalendarFile(exportName: 'invite.ics');
        if (filename == null) return false;
        await File(filename).writeAsBytes(encodeIcalendar(reply), flush: true);
        return true;
      case ReplyDelivery.thunderbird:
        final directory = await Directory.systemTemp.createTemp(
          'easycalendar-reply-',
        );
        final file = File(path.join(directory.path, 'invite.ics'));
        try {
          await file.writeAsBytes(encodeIcalendar(reply), flush: true);
          final result = await Process.run('xdg-email', [
            '--subject',
            subject.replaceAll(RegExp(r'[\r\n]'), ' '),
            '--body',
            body,
            '--attach',
            file.path,
            Uri(scheme: 'mailto', path: recipient).toString(),
          ]);
          if (result.exitCode != 0) {
            throw const FileSystemException('Mail composer failed');
          }
          return true;
        } on Exception {
          await directory.delete(recursive: true);
          rethrow;
        }
    }
  }

  Future<void> _load() async {
    try {
      final account = await widget.cache.account();
      await widget.preferences.load();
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
    final zone = widget.zone;
    final index = snapshot.resources.length > 50
        ? await EventIndex.buildInWorker(snapshot, zone)
        : EventIndex(snapshot, zone);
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
      _principalAddresses = {};
      _error = null;
    });
    await widget.preferences.load();
    await _reload();
    _sync();
  }

  void _sync() {
    final account = _account;
    if (!mounted || account == null || _runningSync != null || _accountOpen) {
      return;
    }
    _addressLookup = _loadAddresses(account);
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

  Future<void> _setCalendarVisibility(Uri href, bool visible) async {
    try {
      await widget.cache.setVisible(href, visible);
      await _reload();
    } on Exception {
      throw CalendarError.storage;
    }
  }

  Future<void> _toggle(Uri href, bool visible) async {
    try {
      await _setCalendarVisibility(href, visible);
    } on CalendarError catch (error) {
      if (mounted) setState(() => _error = error);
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
    await widget.preferences.save(preferences);
  }

  Future<T> _write<T>(Future<T> operation, {Uri? remember}) async {
    _activeWrite = operation;
    try {
      final result = await operation;
      if (mounted && remember != null) {
        try {
          await widget.preferences.save({'lastCalendar': remember.toString()});
        } on Exception {
          if (mounted) setState(() => _error = CalendarError.storage);
        }
      }
      return result;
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
    CalendarDisplay.of(context);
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_receiveFiles());
    });
    return CalendarScreen(
      key: _screen,
      invitations: InvitationActions(
        addresses: {
          ..._principalAddresses,
          for (final address in (_preferences['calendarAliases'] ?? '').split(
            RegExp(r'[,\s]+'),
          ))
            if (mailbox(address) case final valid?) valid.toLowerCase(),
        },
        find: (invitation) async {
          await _addressLookup;
          return _service.write(
            account,
            widget.zone,
            (writer) => writer.findInvitation(invitation),
          );
        },
        respond: (invitation, action, identity, calendar, existing) => _write(
          _service.write(
            account,
            widget.zone,
            (writer) => writer.respond(
              invitation,
              action,
              identity,
              calendar,
              existing,
              _defaults(
                invitation.event.property('DTSTART')?.rawValue.length == 8
                    ? 'allDayReminders'
                    : 'timedReminders',
              ),
            ),
          ),
          remember: calendar,
        ),
        deliver: _deliverReply,
        mailPreferences: (values, password) async {
          if (password != null) {
            await const DesktopPasswords().write('reply-smtp', password);
          }
          await widget.preferences.save(values);
          if (mounted) setState(() {});
        },
      ),
      createCalendar: (name) => _write(_service.createCalendar(account, name)),
      setCalendarVisibility: _setCalendarVisibility,
      updateCalendar: (shown, name, color) =>
          _write(_service.updateCalendar(account, shown, name, color)),
      importFile: (calendar, bytes, choose) => _write(
        _service.write(
          account,
          widget.zone,
          (writer) =>
              writer.importFile(calendar, bytes, chooseCollision: choose),
        ),
        remember: calendar,
      ),
      exportCalendar: (calendar) async => calendarExport(
        (await widget.cache.snapshot()).resources.where(
          (resource) => resource.calendar == calendar,
        ),
      ),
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
