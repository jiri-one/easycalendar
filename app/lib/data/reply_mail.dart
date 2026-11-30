import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../core/event_edit.dart';
import '../core/invitation.dart';
import '../core/icalendar.dart';

enum SmtpSecurity { starttls, tls }

class SmtpSettings {
  const SmtpSettings(this.values);

  final Map<String, String> values;
  String get host => values['smtpHost'] ?? '';
  int get port {
    final value = values['smtpPort'] ?? '';
    return value.isEmpty
        ? (security == SmtpSecurity.tls ? 465 : 587)
        : int.tryParse(value) ?? 0;
  }

  SmtpSecurity get security =>
      SmtpSecurity.values.asNameMap()[values['smtpSecurity']] ??
      SmtpSecurity.starttls;
  String get username => values['smtpUser'] ?? '';
  String get sender => values['smtpSender'] ?? '';
  String get fingerprint =>
      (values['smtpFingerprint'] ?? '').replaceAll(':', '').toLowerCase();
  bool get loopback =>
      ['127.0.0.1', '::1', 'localhost'].contains(host.toLowerCase());

  bool get valid => RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(host) || host == '::1';

  void validate() {
    if (!valid ||
        port < 1 ||
        port > 65535 ||
        mailbox(sender) == null ||
        username.contains('\u0000') ||
        fingerprint.isNotEmpty &&
            (!loopback || !RegExp(r'^[0-9a-f]{64}$').hasMatch(fingerprint))) {
      throw const FormatException('Invalid SMTP settings');
    }
  }
}

class ReplyMail {
  ReplyMail({
    required this.sender,
    required this.recipient,
    required this.subject,
    required this.body,
    required this.reply,
  }) {
    if (mailbox(sender) != sender || mailbox(recipient) != recipient) {
      throw const FormatException('Invalid mail address');
    }
  }

  final String sender;
  final String recipient;
  final String subject;
  final String body;
  final String reply;

  String mime(DateTime timestamp) {
    final id = randomCalendarUid();
    final mixed = 'easycalendar-mixed-$id';
    final alternative = 'easycalendar-alternative-$id';
    final replyBytes = encodeIcalendar(reply);
    final fields = <String>[
      'From: <$sender>',
      'To: <$recipient>',
      'Subject: ${_subject(subject)}',
      'Date: ${_date(timestamp.toUtc())}',
      'Message-ID: <$id@${sender.split('@').last}>',
      'MIME-Version: 1.0',
      'Content-Type: multipart/mixed; boundary="$mixed"',
      '',
      '--$mixed',
      'Content-Type: multipart/alternative; boundary="$alternative"',
      '',
      '--$alternative',
      'Content-Type: text/plain; charset=UTF-8',
      'Content-Transfer-Encoding: base64',
      '',
      _base64(utf8.encode(body)),
      '--$alternative',
      'Content-Type: text/calendar; method=REPLY; charset=UTF-8',
      'Content-Transfer-Encoding: base64',
      '',
      _base64(replyBytes),
      '--$alternative--',
      '--$mixed',
      'Content-Type: application/ics; name="invite.ics"',
      'Content-Disposition: attachment; filename="invite.ics"',
      'Content-Transfer-Encoding: base64',
      '',
      _base64(replyBytes),
      '--$mixed--',
      '',
    ];
    return fields.join('\r\n');
  }
}

String _base64(List<int> bytes) =>
    RegExp(r'.{1,76}')
        .allMatches(base64Encode(bytes))
        .map((line) => line[0])
        .join('\r\n');

String _subject(String input) {
  final words = <String>[];
  var bytes = <int>[];
  for (final rune in input.replaceAll(RegExp(r'[\r\n]'), ' ').runes) {
    final value = utf8.encode(String.fromCharCode(rune));
    if (bytes.length + value.length > 42) {
      words.add('=?UTF-8?B?${base64Encode(bytes)}?=');
      bytes = [];
    }
    bytes.addAll(value);
  }
  if (bytes.isNotEmpty) words.add('=?UTF-8?B?${base64Encode(bytes)}?=');
  return words.join('\r\n ');
}

String _date(DateTime instant) {
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  String two(int value) => value.toString().padLeft(2, '0');
  return '${weekdays[instant.weekday - 1]}, ${instant.day} '
      '${months[instant.month - 1]} ${instant.year} '
      '${two(instant.hour)}:${two(instant.minute)}:${two(instant.second)} +0000';
}

class SmtpFailure implements Exception {
  const SmtpFailure({this.uncertain = false});
  final bool uncertain;
}

Future<void> sendReply(
  SmtpSettings settings,
  String? password,
  ReplyMail mail,
) async {
  settings.validate();
  if (settings.username.isNotEmpty &&
      (password == null || password.contains('\u0000'))) {
    throw const FormatException('SMTP password is missing or invalid');
  }
  final stamp = DateTime.now();
  final host = settings.host;
  final pinned = settings.fingerprint.isNotEmpty;
  bool matches(X509Certificate? certificate) =>
      certificate != null &&
      sha256.convert(certificate.der).toString() == settings.fingerprint;
  final connectHost = pinned && host.toLowerCase() == 'localhost'
      ? '127.0.0.1'
      : host;

  Socket? connection;
  _SmtpSession? session;
  var transmitted = false;
  try {
    connection = await Socket.connect(
      connectHost,
      settings.port,
      timeout: _timeout,
    );
    Future<SecureSocket> secure(Socket raw) async {
      final upgraded = await SecureSocket.secure(
        raw,
        host: host,
        onBadCertificate: pinned ? matches : null,
      ).timeout(_timeout);
      if (pinned && !matches(upgraded.peerCertificate)) {
        upgraded.destroy();
        throw const SmtpFailure();
      }
      return upgraded;
    }

    if (settings.security == SmtpSecurity.tls) {
      connection = await secure(connection);
    }
    session = _SmtpSession(connection);
    await session.expect(220);
    var features = await session.command('EHLO localhost', 250);
    if (settings.security == SmtpSecurity.starttls) {
      if (!features.any((line) => line.trim().toUpperCase() == 'STARTTLS')) {
        throw const SmtpFailure();
      }
      await session.command('STARTTLS', 220);
      connection = await secure(connection);
      session = _SmtpSession(connection);
      features = await session.command('EHLO localhost', 250);
    }
    if (settings.username.isNotEmpty) {
      final auth = features
          .where((line) => line.toUpperCase().startsWith('AUTH '))
          .expand((line) => line.toUpperCase().split(RegExp(r'\s+')))
          .toSet();
      if (auth.contains('PLAIN')) {
        final token = base64Encode(
          utf8.encode('\u0000${settings.username}\u0000$password'),
        );
        await session.command('AUTH PLAIN $token', 235);
      } else if (auth.contains('LOGIN')) {
        await session.command('AUTH LOGIN', 334);
        await session.command(
          base64Encode(utf8.encode(settings.username)),
          334,
        );
        await session.command(base64Encode(utf8.encode(password!)), 235);
      } else {
        throw const SmtpFailure();
      }
    }
    await session.command('MAIL FROM:<${mail.sender}>', 250);
    await session.command('RCPT TO:<${mail.recipient}>', 250, alternate: 251);
    await session.command('DATA', 354);
    transmitted = true;
    final content = mail
        .mime(stamp)
        .replaceAllMapped(RegExp(r'^\.', multiLine: true), (_) => '..');
    await session.command('$content.', 250, anySuccess: true);
  } catch (error) {
    if (error is _SmtpRejected) throw const SmtpFailure();
    throw SmtpFailure(uncertain: transmitted);
  } finally {
    connection?.destroy();
    await session?.closeReader();
  }
}

const _timeout = Duration(seconds: 15);

class _SmtpRejected implements Exception {
  const _SmtpRejected();
}

class _SmtpSession {
  _SmtpSession(this.socket)
    : lines = StreamIterator(
        socket
            .cast<List<int>>()
            .transform(const AsciiDecoder(allowInvalid: true))
            .transform(const LineSplitter()),
      );

  final Socket socket;
  final StreamIterator<String> lines;

  Future<void> closeReader() => lines.cancel();

  Future<List<String>> command(
    String value,
    int code, {
    int? alternate,
    bool anySuccess = false,
  }) async {
    socket.write('$value\r\n');
    await socket.flush().timeout(_timeout);
    return expect(code, alternate: alternate, anySuccess: anySuccess);
  }

  Future<List<String>> expect(
    int code, {
    int? alternate,
    bool anySuccess = false,
  }) async {
    final values = <String>[];
    for (var count = 0; count < 100; count++) {
      if (!await lines.moveNext().timeout(_timeout)) {
        throw const SocketException('SMTP closed');
      }
      final line = lines.current;
      if (line.length < 3 || line.length > 512) throw const SmtpFailure();
      final status = int.tryParse(line.substring(0, 3));
      if (status == null) throw const SmtpFailure();
      if (status >= 400 &&
          status < 600 &&
          (line.length == 3 || line[3] == ' ')) {
        throw const _SmtpRejected();
      }
      if (status != code &&
          status != alternate &&
          !(anySuccess && status >= 200 && status < 300)) {
        throw const SmtpFailure();
      }
      if (line.length == 3) return values;
      values.add(line.substring(4));
      if (line[3] == ' ') return values;
      if (line[3] != '-') throw const SmtpFailure();
    }
    throw const SmtpFailure();
  }
}
