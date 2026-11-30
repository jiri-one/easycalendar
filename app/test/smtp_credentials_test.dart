import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/smtp_credentials.dart';
import 'package:flutter_test/flutter_test.dart';

class _Passwords implements PasswordStore {
  final values = {'reply-smtp': 'legacy-test-password'};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

const _settings = {
  'replyDelivery': 'smtp',
  'smtpHost': 'old.example.invalid',
  'smtpPort': '587',
  'smtpUser': 'legacy-user',
  'smtpSender': 'sender@example.invalid',
};

void main() {
  test('migration binds the legacy SMTP password, then retires it after changing identity', () async {
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    await cache.setPreferences(_settings);
    final passwords = _Passwords();
    final provider = SmtpCredentials(cache, passwords);

    final legacy = await provider.read();
    final legacyBinding = (await cache.preferences())['smtpPasswordKey'];
    expect(legacy.password, 'legacy-test-password');
    expect(legacyBinding, isNot('reply-smtp'));
    expect(passwords.values.keys.single, legacyBinding);
    for (final patch in [
      {'smtpHost': 'other.example.invalid'},
      {'smtpPort': '465'},
      {'smtpUser': 'other-user'},
    ]) {
      await expectLater(
        provider.save(patch, null),
        throwsA(isA<SmtpPasswordRequired>()),
      );
      expect((await provider.read()).password, 'legacy-test-password');
    }
    await provider.save({
      'smtpHost': 'other.example.invalid',
    }, 'new-test-password');
    final next = await provider.read();
    expect(next.settings.host, 'other.example.invalid');
    expect(next.password, 'new-test-password');
    expect(passwords.values.keys.single, isNot(legacyBinding));
    expect(passwords.values.values.single, 'new-test-password');
  });

  test('legacy binding cannot migrate to the newly entered endpoint', () async {
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    await cache.setPreferences(_settings);
    final passwords = _Passwords();
    final provider = SmtpCredentials(cache, passwords);
    await expectLater(
      provider.save({'smtpHost': 'new.example.invalid'}, null),
      throwsA(isA<SmtpPasswordRequired>()),
    );
    expect((await cache.preferences())['smtpHost'], _settings['smtpHost']);
    expect(passwords.values.keys, ['reply-smtp']);
  });
}
