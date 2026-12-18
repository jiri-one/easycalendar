import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_preferences.dart';
import '../core/invitation.dart';
import 'account_service.dart';
import 'cache.dart';
import 'caldav.dart';
import 'event_writer.dart';
import 'sync.dart';

typedef ReminderProfile = ({
  Account? account,
  CalendarPreferences preferences,
  List<CalendarInfo> calendars,
});

String reminderAccountId(Account account) => sha256
    .convert(
      utf8.encode(jsonEncode([account.url.toString(), account.username])),
    )
    .toString();

Future<ReminderProfile> readReminderProfile(String directory) async {
  final file = path.join(directory, 'calendar.sqlite');
  if (!await File(file).exists()) {
    return (
      account: null,
      preferences: const CalendarPreferences(),
      calendars: <CalendarInfo>[],
    );
  }
  final cache = await CalendarCache.openReadOnly(file);
  try {
    final account = await cache.account();
    final preferences = CalendarPreferences(await cache.preferences());
    final calendars = await cache.calendars();
    if ((await cache.account())?.secretKey != account?.secretKey) {
      throw const FileSystemException(
        'The calendar account changed during refresh',
      );
    }
    return (account: account, preferences: preferences, calendars: calendars);
  } finally {
    await cache.close();
  }
}

Future<String> openReminderDirectory(String directory) async {
  final folder = path.join(directory, 'reminders');
  if (!await Directory(folder).exists()) {
    await Process.run('mkdir', ['-m', '700', '--', folder]);
  }
  final status = await FileStat.stat(folder);
  if (status.type != FileSystemEntityType.directory ||
      status.mode & 0x3f != 0 ||
      await FileSystemEntity.isLink(folder)) {
    throw const FileSystemException(
      'Reminders need a private storage directory',
    );
  }
  return folder;
}

typedef ReminderSnapshot = ({CalendarSnapshot calendar, Set<String> addresses});

class ReminderCalendar {
  ReminderCalendar(
    this.directory,
    this.passwords,
    this.httpClient, {
    this.now = DateTime.now,
  });

  final String directory;
  final PasswordStore passwords;
  final http.Client httpClient;
  final DateTime Function() now;
  CalendarCache? _cache;
  var _history = WriteHistory();
  Set<String> _principalAddresses = {};

  static const _addressPreference = 'reminderPrincipalAddresses';

  Future<String> configure(Account account) async {
    final folder = await openReminderDirectory(directory);
    final cache = _cache ??= await CalendarCache.open(
      path.join(folder, 'cache.sqlite'),
    );
    final previous = await cache.account();
    if (previous?.secretKey != account.secretKey) {
      final replace =
          previous == null ||
          reminderAccountId(previous) != reminderAccountId(account);
      if (replace) {
        _history = WriteHistory();
        await cache.setPreferences({_addressPreference: '[]'});
      }
      await cache.setAccount(account, [], replace: replace);
    }
    _principalAddresses = _decodeAddresses(
      (await cache.preferences())[_addressPreference],
    );
    return folder;
  }

  Set<String> _decodeAddresses(String? value) {
    if (value == null) return {};
    try {
      final decoded = jsonDecode(value);
      return decoded is List ? decoded.whereType<String>().toSet() : {};
    } on FormatException {
      return {};
    }
  }

  Future<CalDavClient> _dav(Account account) async {
    final password = await passwords.read(account.secretKey);
    if (password == null || password.isEmpty) throw CalendarError.noPassword;
    return CalDavClient(httpClient, account, password);
  }

  Future<bool> sync(Account account) async {
    final dav = await _dav(account);
    final changed = await CalendarSync(_cache!, dav).run();
    try {
      final addresses = await dav.calendarAddresses();
      if (addresses.length == _principalAddresses.length &&
          addresses.containsAll(_principalAddresses)) {
        return changed;
      }
      await _cache!.setPreferences({
        _addressPreference: jsonEncode(addresses.toList()),
      });
      _principalAddresses = addresses;
      return true;
    } on Exception {
      return changed;
    }
  }

  Future<ReminderSnapshot> snapshot(ReminderProfile profile) async {
    final snapshot = await _cache!.snapshot();
    final desktop = {
      for (final calendar in profile.calendars) calendar.href: calendar,
    };
    return (
      calendar: CalendarSnapshot([
        for (final calendar in snapshot.calendars)
          CalendarInfo(
            href: calendar.href,
            name: calendar.name,
            color: calendar.color,
            available: calendar.available,
            readOnly: calendar.readOnly,
            visible: desktop[calendar.href]?.visible ?? calendar.visible,
            marker: desktop[calendar.href]?.marker ?? calendar.marker,
          ),
      ], snapshot.resources),
      addresses: {
        ..._principalAddresses,
        for (final alias in profile.preferences.aliasTokens)
          if (mailbox(alias) case final address?) address.toLowerCase(),
      },
    );
  }

  Future<T> write<T>(
    Account account,
    tz.Location zone,
    Future<T> Function(EventWriter) change,
  ) async => change(
    EventWriter(
      _cache!,
      await _dav(account),
      zone,
      now: now,
      history: _history,
    ),
  );

  Future<void> close() async => _cache?.close();
}
