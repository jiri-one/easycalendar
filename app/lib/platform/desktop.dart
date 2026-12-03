import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show Locale;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as path;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/calendar_time.dart';
import '../core/calendar_preferences.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import 'calendar_files.dart';
import 'linux_time_zone.dart';

export 'calendar_files.dart' show writeCalendarFile;

const _channel = MethodChannel('easycalendar/desktop');

class DesktopAppearance {
  const DesktopAppearance({
    this.family = 'Sans',
    this.points = 10.5,
    this.textScale = 1,
    this.messages,
    this.timeLocale,
    this.firstWeekday,
    this.minimumDays,
    this.families = const [],
  });

  final String family;
  final double points;
  final double textScale;
  final String? messages;
  final String? timeLocale;
  final int? firstWeekday;
  final int? minimumDays;
  final List<String> families;

  Locale? localeFor(CalendarLanguage language, {Locale? systemOverride}) =>
      switch (language) {
        CalendarLanguage.cs => const Locale('cs'),
        CalendarLanguage.en => const Locale('en'),
        CalendarLanguage.system =>
          systemOverride ??
              switch (calendarMessageLanguage(messages)) {
                final name? => Locale(name),
                null => null,
              },
      };

  double textScaleFor(CalendarPreferences preferences) {
    final size = preferences.fontFamily == null
        ? points
        : preferences.fontPoints;
    return size * (96 / 72) / 14 * textScale;
  }

  static Future<DesktopAppearance> read() async {
    try {
      final data = await _channel.invokeMapMethod<String, Object?>(
        'getAppearance',
      );
      if (data == null) return const DesktopAppearance();
      final family = (data['family'] as String?)?.split(',').first.trim();
      final size = (data['points'] as num?)?.toDouble();
      final scale = (data['scale'] as num?)?.toDouble();
      return DesktopAppearance(
        family: family == null || family.isEmpty ? 'Sans' : family,
        points: size != null && size.isFinite && size > 0 ? size : 10.5,
        textScale: scale != null && scale.isFinite && scale > 0 ? scale : 1,
        messages: data['messages'] as String?,
        timeLocale: data['timeLocale'] as String?,
        firstWeekday: posixWeekday(
          data['weekOrigin'] as int? ?? 0,
          data['firstWeekday'] as int? ?? 0,
        ),
        minimumDays: data['minimumDays'] as int?,
        families: ((data['families'] as List?) ?? [])
            .whereType<String>()
            .toList(),
      );
    } on MissingPluginException {
      return const DesktopAppearance();
    } on PlatformException {
      return const DesktopAppearance();
    }
  }
}

Future<String?> chooseCalendarFile({String? exportName}) =>
    _channel.invokeMethod<String>(
      exportName == null ? 'openCalendarFile' : 'saveCalendarFile',
      exportName,
    );

Future<({List<MeetingInvitation> invitations, List<IcalComponent> calendars})>
readCalendarFile(String filename) => Isolate.run(() async {
  final regular = await Process.run('test', ['-f', filename]);
  if (regular.exitCode != 0) {
    throw const FormatException('Expected a regular file');
  }
  final file = File(filename);
  if (await file.length() > maxCalendarBytes) throw const CalendarInputLimit();
  final bytes = await readCalendarBytes(file.openRead(), maxCalendarBytes);
  final document = IcalDocument.parse(decodeIcalendar(bytes));
  final invitations = fileInvitations(document);
  final calendars = invitations.isEmpty
      ? importCalendarDocument(document)
      : <IcalComponent>[];
  return (invitations: invitations, calendars: calendars);
});

final _replyDirectoryName = RegExp(r'^easycalendar-reply-[a-zA-Z0-9]+$');
const _draftLifetime = Duration(hours: 24);

Future<void> cleanReplyDrafts(Directory runtime, {DateTime? now}) async {
  final cutoff = (now ?? DateTime.now()).subtract(_draftLifetime);
  await for (final entry in runtime.list(followLinks: false)) {
    if (entry is! Directory ||
        !_replyDirectoryName.hasMatch(path.basename(entry.path))) {
      continue;
    }
    try {
      if ((await entry.stat()).modified.isBefore(cutoff)) {
        await entry.delete(recursive: true);
      }
    } on FileSystemException {
      continue;
    }
  }
}

Future<void> cleanDesktopReplyDrafts() async {
  final runtime = Platform.environment['XDG_RUNTIME_DIR'];
  if (runtime == null || !path.isAbsolute(runtime)) return;
  try {
    await cleanReplyDrafts(Directory(runtime));
  } on FileSystemException {
    return;
  }
}

String _mailtoEncode(String value) =>
    Uri.encodeComponent(value).replaceAllMapped(
      RegExp(r"[!'()*]"),
      (match) => '%${match[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}',
    );

Future<void> composeCalendarReply(
  String recipient,
  String subject,
  String body,
  String reply, {
  Directory? runtime,
  String executable = 'xdg-email',
}) async {
  if (mailbox(recipient) != recipient || recipient.contains("'")) {
    throw const FormatException('Mail composer cannot represent this address');
  }
  final location = runtime?.path ?? Platform.environment['XDG_RUNTIME_DIR'];
  if (location == null || !path.isAbsolute(location)) {
    throw const FileSystemException('Desktop runtime directory unavailable');
  }
  final canonical = await Directory(location).resolveSymbolicLinks();
  if (canonical.contains(RegExp(r"[',\r\n]"))) {
    throw const FileSystemException(
      'Mail composer cannot represent the runtime path',
    );
  }
  runtime = Directory(canonical);
  await cleanReplyDrafts(runtime);
  final directory = await runtime.createTemp('easycalendar-reply-');
  final file = path.join(directory.path, 'invite.ics');
  final at = recipient.lastIndexOf('@');
  final local = _mailtoEncode(recipient.substring(0, at));
  final domain = _mailtoEncode(recipient.substring(at + 1));
  final encodedSubject = _mailtoEncode(
    subject.replaceAll(RegExp(r'[\r\n]'), ' '),
  );
  final encodedBody = _mailtoEncode(
    body.replaceAll(RegExp(r'\r\n|\r|\n'), '\r\n'),
  );
  final mailto =
      'mailto:$local@$domain?subject=$encodedSubject&body=$encodedBody';
  try {
    await writeCalendarFile(file, encodeIcalendar(reply));
    final result = await Process.run(executable, ['--attach', file, mailto]);
    if (result.exitCode != 0) {
      throw const FileSystemException('Mail composer failed');
    }
  } catch (_) {
    await directory.delete(recursive: true);
    rethrow;
  }
}

Future<List<String>> takeCalendarFiles() async {
  return (await _channel.invokeListMethod<String>('takeCalendarFiles')) ?? [];
}

void setDesktopHandlers({
  void Function(String)? drop,
  void Function()? open,
  void Function()? sync,
  Future<bool> Function(String, Uri, bool, bool)? compareVisibility,
}) {
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'dropCalendarFile' && call.arguments is String) {
      drop?.call(call.arguments as String);
    }
    if (call.method == 'calendarFilesAvailable') open?.call();
    if (call.method == 'syncCalendar') sync?.call();
    if (call case MethodCall(
      method: 'compareCalendarVisibility',
      arguments: [
        final String key,
        final String href,
        final bool expected,
        final bool visible,
      ],
    )) {
      return compareVisibility?.call(key, Uri.parse(href), expected, visible);
    }
    return null;
  });
}

Future<void> markCalendarControlReady() async {
  try {
    await _channel.invokeMethod<void>('calendarControlReady');
  } on MissingPluginException {
    return;
  } on PlatformException {
    return;
  }
}

Future<tz.Location?> systemZone({tz.Location? previous}) async {
  if (tz.timeZoneDatabase.locations.isEmpty) zones.initializeTimeZones();
  try {
    final packagedZone = resolveCalendarZone(
      (await _channel.invokeMethod<String>('getTimeZone')) ?? '',
    );
    if (packagedZone == null) return null;
    if (packagedZone.name == previous?.name) return previous;
    final zone = await extendLinuxZone(packagedZone);
    tz.timeZoneDatabase.locations[zone.name] = zone;
    return zone;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

Future<String> desktopCacheDirectory() async {
  final directory = await _channel.invokeMethod<String>('getCacheDirectory');
  if (directory == null) throw StateError('Application storage is unavailable');
  return directory;
}

class DesktopPasswords implements PasswordStore {
  const DesktopPasswords();
  static const _storage = FlutterSecureStorage();

  String _name(String key) => 'one.jiri.easycalendar.account.$key';

  @override
  Future<String?> read(String key) => _storage.read(key: _name(key));

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: _name(key), value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: _name(key));
}
