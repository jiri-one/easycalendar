import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/invitation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/data/reply_mail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'invitation_test.dart' show sample, identities;

void main() {
  setUpAll(zones.initializeTimeZones);
  for (final mode in SmtpSecurity.values) {
    test(
      'sends verified iMIP MIME to a pinned loopback ${mode.name} sink',
      () async {
        final directory = await Directory('../.ai').createTemp('smtp-test-');
        addTearDown(() => directory.delete(recursive: true));
        final cert = '${directory.path}/cert.pem';
        final key = '${directory.path}/key.pem';
        final generated = await Process.run('openssl', [
          'req',
          '-x509',
          '-newkey',
          'rsa:2048',
          '-nodes',
          '-keyout',
          key,
          '-out',
          cert,
          '-days',
          '1',
          '-subj',
          '/CN=127.0.0.1',
          '-addext',
          'subjectAltName=IP:127.0.0.1',
        ]);
        expect(generated.exitCode, 0);
        final sink = await Process.start('python3', [
          'test/support/smtp_sink.py',
          cert,
          key,
          mode.name,
        ]);
        addTearDown(sink.kill);
        final stderr = sink.stderr.transform(utf8.decoder).join();
        final lines = StreamIterator(
          sink.stdout.transform(utf8.decoder).transform(const LineSplitter()),
        );
        addTearDown(lines.cancel);
        expect(
          await lines.moveNext().timeout(const Duration(seconds: 8)),
          isTrue,
        );
        final probe = jsonDecode(lines.current) as Map<String, dynamic>;
        final invitation = sample('google');
        final reply = invitation.reply(
          invitation.invitees(identities).single,
          InvitationAction.accept,
          DateTime.utc(2026),
          tz.UTC,
        );
        final settings = SmtpSettings({
          'smtpHost': '127.0.0.1',
          'smtpPort': '${probe['port']}',
          'smtpSecurity': mode.name,
          'smtpUser': 'test-user',
          'smtpSender': identities.single,
          'smtpFingerprint': probe['fingerprint'] as String,
        });
        await sendReply(
          settings,
          'test-password',
          ReplyMail(
            sender: settings.sender,
            recipient: invitation.recipient!,
            subject: 'Odpověď na schůzku',
            body: 'Potvrzeno.',
            reply: reply,
          ),
        );
        expect(
          await lines.moveNext().timeout(const Duration(seconds: 8)),
          isTrue,
        );
        final result = jsonDecode(lines.current) as Map<String, dynamic>;
        expect(await sink.exitCode, 0, reason: await stderr);
        expect(result['subject'], 'Odpověď na schůzku');
        expect(result['root'], 'multipart/mixed');
        expect(result['alternative'], 'multipart/alternative');
        final parts = (result['parts'] as List).cast<Map<String, dynamic>>();
        expect(parts.map((part) => part['type']), [
          'text/plain',
          'text/calendar',
          'application/ics',
        ]);
        expect(parts[1]['method'], 'REPLY');
        expect(parts[1]['charset'], 'utf-8');
        expect(parts[2]['filename'], 'invite.ics');
        expect(
          base64Decode(parts[1]['data'] as String),
          encodeIcalendar(reply),
        );
        expect(
          base64Decode(parts[2]['data'] as String),
          encodeIcalendar(reply),
        );
      },
    );
  }

  test('rejects a certificate pin for SMTP outside loopback', () {
    expect(
      () => SmtpSettings({
        'smtpHost': 'example.invalid',
        'smtpSender': 'test@example.invalid',
        'smtpFingerprint': 'a' * 64,
      }).validate(),
      throwsFormatException,
    );
  });
}
