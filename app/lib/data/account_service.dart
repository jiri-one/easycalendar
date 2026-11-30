import 'dart:async';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../core/calendar.dart';
import 'cache.dart';
import 'caldav.dart';
import 'sync.dart';

enum CalendarError {
  network,
  authentication,
  protocol,
  origin,
  noCalendars,
  secret,
  noPassword,
  storage,
}

class CalendarService {
  CalendarService(this.cache, this.passwords, this.httpClient);

  final CalendarCache cache;
  final PasswordStore passwords;
  final http.Client httpClient;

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

  Future<void> sync(Account account) async {
    final String? password;
    try {
      password = await passwords.read(account.secretKey);
    } on Exception {
      throw CalendarError.secret;
    }
    final value = password;
    if (value == null) throw CalendarError.noPassword;
    await _network(
      () => CalendarSync(cache, CalDavClient(httpClient, account, value)).run(),
    );
  }

  Future<T> _network<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on DavFailure catch (error) {
      if (error.status == 401 || error.status == 403) {
        throw CalendarError.authentication;
      }
      if (error.operation == 'origin') throw CalendarError.origin;
      if (error.operation == 'calendar discovery') {
        throw CalendarError.noCalendars;
      }
      throw CalendarError.protocol;
    } on http.ClientException {
      throw CalendarError.network;
    } on TimeoutException {
      throw CalendarError.network;
    } on FormatException {
      throw CalendarError.protocol;
    }
  }
}
