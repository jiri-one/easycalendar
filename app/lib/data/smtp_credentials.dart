import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../core/calendar.dart';
import '../core/event_edit.dart';
import 'cache.dart';
import 'reply_mail.dart';

class SmtpPasswordRequired implements Exception {
  const SmtpPasswordRequired();
}

class SmtpCredentials {
  SmtpCredentials(this.cache, this.passwords);

  final CalendarCache cache;
  final PasswordStore passwords;

  static const _legacyKey = 'reply-smtp';
  static const _reference = 'smtpPasswordKey';
  static const _retired = 'smtpRetiredPasswordKeys';

  Future<void> _pending = Future.value();

  Future<T> _ordered<T>(Future<T> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static String _prefix(SmtpSettings settings) {
    final identity = jsonEncode([
      settings.host.toLowerCase(),
      settings.port,
      settings.username,
    ]);
    return 'reply-smtp-${sha256.convert(utf8.encode(identity))}-';
  }

  static String? _boundKey(Map<String, String> values) {
    final settings = SmtpSettings(values);
    final key = values[_reference];
    return settings.username.isNotEmpty &&
            key != null &&
            key.startsWith(_prefix(settings))
        ? key
        : null;
  }

  Future<({SmtpSettings settings, String? password})> read() =>
      _ordered(() async {
        var values = await cache.preferences();
        final settings = SmtpSettings(values)..validate();
        if (settings.username.isEmpty) {
          return (settings: settings, password: null);
        }
        values = await _migrate(values);
        final key = _boundKey(values);
        final password = key == null ? null : await passwords.read(key);
        if (password == null || password.isEmpty) {
          throw const SmtpPasswordRequired();
        }
        return (settings: settings, password: password);
      });

  Future<void> save(Map<String, String> changes, String? password) =>
      _ordered(() async {
        var before = await cache.preferences();
        final proposed = {...before, ...changes};
        final settings = SmtpSettings(proposed);
        final usesSmtp = proposed['replyDelivery'] == 'smtp';
        if (usesSmtp) settings.validate();
        final original = SmtpSettings(before);
        final sameIdentity = _prefix(original) == _prefix(settings);
        if (usesSmtp && settings.username.isNotEmpty && password == null) {
          if (!sameIdentity) throw const SmtpPasswordRequired();
          before = await _migrate(before);
          if (_boundKey(before) == null) throw const SmtpPasswordRequired();
        }
        final oldKey = before[_reference] ?? _legacyKey;
        final existing = sameIdentity ? before[_reference] : null;
        final newPassword = settings.username.isNotEmpty ? password : null;
        final newKey = newPassword == null
            ? existing ?? ''
            : '${_prefix(settings)}${randomCalendarUid()}';
        await _commit(
          before,
          changes,
          newKey,
          newPassword,
          oldKey,
          preservesLegacy:
              sameIdentity && before[_reference] == null && newPassword == null,
        );
      });

  Future<Map<String, String>> _migrate(Map<String, String> values) async {
    if (values.containsKey(_reference)) return values;
    final settings = SmtpSettings(values)..validate();
    final password = await passwords.read(_legacyKey);
    if (password == null || password.isEmpty) return values;
    final key = '${_prefix(settings)}${randomCalendarUid()}';
    await _commit(values, const {}, key, password, _legacyKey);
    return cache.preferences();
  }

  Future<void> _commit(
    Map<String, String> before,
    Map<String, String> changes,
    String key,
    String? password,
    String oldKey, {
    bool preservesLegacy = false,
  }) async {
    final retired = {
      ...?before[_retired]?.split(',').where((key) => key.isNotEmpty),
      if (!preservesLegacy && oldKey.isNotEmpty && oldKey != key) oldKey,
    }..remove(key);
    if (password != null) await passwords.write(key, password);
    try {
      await cache.setPreferences({
        ...changes,
        if (!preservesLegacy) _reference: key,
        _retired: retired.join(','),
      });
    } catch (_) {
      if (password != null) await _remove(key);
      rethrow;
    }
    final removed = <String>{};
    for (final key in retired) {
      if (await _remove(key)) removed.add(key);
    }
    if (removed.isNotEmpty) {
      try {
        await cache.setPreferences({
          _retired: retired.difference(removed).join(','),
        });
      } on Exception {
        // Retrying an already deleted key is safe.
      }
    }
  }

  Future<bool> _remove(String key) async {
    try {
      await passwords.delete(key);
      return true;
    } on Exception {
      return false;
    }
  }
}
