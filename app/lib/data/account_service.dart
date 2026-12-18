import 'dart:async';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/event_edit.dart';
import '../core/icalendar.dart';
import 'cache.dart';
import 'caldav.dart';
import 'event_writer.dart';
import 'serial_queue.dart';
import 'sync.dart';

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

Object calendarFailure(Object error) => switch (error) {
  DavFailure(status: 401 || 403) => CalendarError.authentication,
  DavFailure(:final problem) => switch (problem) {
    DavProblem.readOnly => CalendarError.authentication,
    DavProblem.origin => CalendarError.origin,
    DavProblem.unverified => CalendarError.writeNeedsSync,
    DavProblem.homeRequired => CalendarError.calendarHomeRequired,
    DavProblem.discovery => CalendarError.noCalendars,
    null => CalendarError.protocol,
  },
  CalendarInputLimit() => CalendarError.inputLimit,
  UnusableResourceEtag() => CalendarError.unusableEtag,
  http.ClientException() || TimeoutException() => CalendarError.network,
  FormatException() => CalendarError.protocol,
  _ => error,
};

class CalendarService {
  CalendarService(this.cache, this.passwords, this.httpClient);

  final CalendarCache cache;
  final PasswordStore passwords;
  final http.Client httpClient;
  final _history = WriteHistory();
  final _queue = SerialQueue();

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
      await passwords.tryDelete(account.secretKey);
      throw CalendarError.storage;
    }
    // A keyring failure cannot undo the committed account change.
    if (previous != null) await passwords.tryDelete(previous.secretKey);
    return account;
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

  Future<bool> sync(Account account) => _queue.run(
    () =>
        _network(() async => CalendarSync(cache, await _client(account)).run()),
  );

  Future<Set<String>> calendarAddresses(Account account) =>
      _network(() async => (await _client(account)).calendarAddresses());

  Future<CalendarInfo> createCalendar(Account account, String name) =>
      _queue.run(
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
  ) => _queue.run(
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
  }) => _queue.run(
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
        if (error.source != null || error.planId != null) rethrow;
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
    } catch (error) {
      final failure = calendarFailure(error);
      if (identical(failure, error)) rethrow;
      throw failure;
    }
  }
}
