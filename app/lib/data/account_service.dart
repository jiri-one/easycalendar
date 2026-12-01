import 'dart:async';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/event_edit.dart';
import '../core/icalendar.dart';
import 'cache.dart';
import 'caldav.dart';
import 'sync.dart';
import 'event_writer.dart';

enum CalendarError {
  network,
  authentication,
  protocol,
  origin,
  noCalendars,
  calendarHomeRequired,
  secret,
  noPassword,
  storage,
  unsupportedEdit,
  unusableEtag,
  inputLimit,
  writeNeedsSync,
}

class CalendarService {
  CalendarService(this.cache, this.passwords, this.httpClient);

  final CalendarCache cache;
  final PasswordStore passwords;
  final http.Client httpClient;
  final _history = WriteHistory();

  Future<Account> connect({
    required Uri url,
    required String username,
    required String password,
    required Account? previous,
  }) async {
    final random = Random.secure();
    final account = Account(
      secretKey: List.generate(
        24,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join(),
      url: url,
      username: username,
    );
    final calendars = await _network(
      () => CalDavClient(httpClient, account, password).discover(),
    );
    if (calendars.isEmpty) throw CalendarError.noCalendars;
    try {
      await passwords.write(account.secretKey, password);
    } on Exception {
      throw CalendarError.secret;
    }
    try {
      await cache.setAccount(
        account,
        calendars,
        replace:
            previous != null &&
            (previous.url != url || previous.username != username),
      );
    } on Exception {
      await _discardPassword(account.secretKey);
      throw CalendarError.storage;
    }
    if (previous != null) await _discardPassword(previous.secretKey);
    return account;
  }

  Future<void> _discardPassword(String key) async {
    try {
      await passwords.delete(key);
    } on Exception catch (_) {
      // A keyring failure cannot undo a committed account change.
    }
  }

  Future<void> _pending = Future.value();

  Future<T> _ordered<T>(Future<T> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<CalDavClient> _client(Account account) async {
    final String? password;
    try {
      password = await passwords.read(account.secretKey);
    } on Exception {
      throw CalendarError.secret;
    }
    if (password == null) throw CalendarError.noPassword;
    return CalDavClient(httpClient, account, password);
  }

  Future<void> sync(Account account) => _ordered(
    () => _network(() async {
      await CalendarSync(cache, await _client(account)).run();
    }),
  );

  Future<Set<String>> calendarAddresses(Account account) =>
      _network(() async => (await _client(account)).calendarAddresses());

  Future<CalendarInfo> createCalendar(Account account, String name) => _ordered(
    () => _network(() async {
      final calendar = await (await _client(account)).createCalendar(name);
      try {
        await cache.saveCalendars([calendar]);
      } on Exception {
        throw CalendarError.writeNeedsSync;
      }
      return calendar;
    }),
  );

  Future<CalendarInfo> updateCalendar(
    Account account,
    CalendarInfo shown,
    String name,
    String? color,
  ) => _ordered(
    () => _network(() async {
      final current = (await cache.calendars())
          .where((c) => c.href == shown.href)
          .firstOrNull;
      if (current?.writable != true) throw CalendarError.unsupportedEdit;
      final client = await _client(account);
      try {
        final saved = await client.updateCalendar(shown, name, color);
        await cache.saveCalendars([saved]);
        return (await cache.calendars()).firstWhere(
          (c) => c.href == saved.href,
        );
      } on ResourceConflict {
        await cache.saveCalendars([await client.readCalendar(shown.href)]);
        rethrow;
      }
    }),
  );

  Future<T> write<T>(
    Account account,
    tz.Location zone,
    Future<T> Function(EventWriter) operation, {
    Set<String> addresses = const {},
  }) => _ordered(
    () => _network(() async {
      try {
        return await operation(
          EventWriter(
            cache,
            await _client(account),
            zone,
            addresses: addresses,
            history: _history,
          ),
        );
      } on UnsupportedEventEdit {
        throw CalendarError.unsupportedEdit;
      } on PartialCalendarWrite catch (error) {
        if (error.source != null) rethrow;
        throw CalendarError.writeNeedsSync;
      } on FormatException {
        throw CalendarError.unsupportedEdit;
      } on StateError {
        throw CalendarError.unsupportedEdit;
      } on ArgumentError {
        throw CalendarError.unsupportedEdit;
      } on UnsupportedError {
        throw CalendarError.unsupportedEdit;
      }
    }),
  );

  Future<T> _network<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on DavFailure catch (error) {
      if (error.status == 401 || error.status == 403) {
        throw CalendarError.authentication;
      }
      if (error.operation == 'origin') throw CalendarError.origin;
      if (error.operation == 'MKCALENDAR verification' ||
          error.operation == 'PROPPATCH verification') {
        throw CalendarError.writeNeedsSync;
      }
      if (error.operation == 'calendar home required') {
        throw CalendarError.calendarHomeRequired;
      }
      if (error.operation == 'calendar discovery') {
        throw CalendarError.noCalendars;
      }
      throw CalendarError.protocol;
    } on CalendarInputLimit {
      throw CalendarError.inputLimit;
    } on UnusableResourceEtag {
      throw CalendarError.unusableEtag;
    } on http.ClientException {
      throw CalendarError.network;
    } on TimeoutException {
      throw CalendarError.network;
    } on FormatException {
      throw CalendarError.protocol;
    }
  }
}
