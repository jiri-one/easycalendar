import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/platform/desktop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory fixture;
  setUp(() async {
    fixture = await Directory('../.ai').createTemp('desktop-test-');
  });
  tearDown(() => fixture.delete(recursive: true));

  test(
    'composer passes one attachment and encodes address and header delimiters',
    () async {
      final executable = File(path.join(fixture.absolute.path, 'xdg-email'));
      await executable.writeAsString(r'''#!/bin/sh
printf '%s\n' "$@" > "$(dirname "$0")/captured"
''');
      expect(
        (await Process.run('chmod', ['0700', executable.path])).exitCode,
        0,
      );
      final recipient = 'a&attach=/canary&cc=x@example.invalid';
      await composeCalendarReply(
        recipient,
        'Team & bcc=someone',
        'Body\n&attach=/canary',
        'fixture',
        executable: executable.path,
        runtime: fixture.absolute,
      );
      final argv = File(path.join(fixture.path, 'captured')).readAsLinesSync();
      expect(argv, hasLength(3));
      expect(argv[0], '--attach');
      expect(path.basename(argv[1]), 'invite.ics');
      expect(await File(argv[1]).readAsString(), 'fixture');
      final uri = Uri.parse(argv[2]);
      expect(uri.scheme, 'mailto');
      expect(Uri.decodeComponent(uri.path), recipient);
      expect(uri.queryParameters, {
        'subject': 'Team & bcc=someone',
        'body': 'Body\r\n&attach=/canary',
      });
      expect(
        await FileStat.stat(argv[1]).then((stat) => stat.mode & 0x1ff),
        0x180,
      );
      expect(argv[2], contains('%26attach%3D%2Fcanary%26cc%3D'));

      await expectLater(
        composeCalendarReply(
          "o'hara@example.invalid",
          'subject',
          'body',
          'fixture',
          executable: executable.path,
          runtime: fixture.absolute,
        ),
        throwsFormatException,
      );
      final draft = File(argv[1]);
      await cleanReplyDrafts(
        fixture,
        now: DateTime.now().add(const Duration(hours: 25)),
      );
      expect(await draft.exists(), isFalse);
      expect(await executable.exists(), isTrue);
    },
  );

  test(
    'atomic export uses 0600 and preserves stricter destination mode',
    () async {
      final target = path.join(fixture.path, 'export.ics');
      await writeCalendarFile(target, utf8.encode('first'));
      expect((await FileStat.stat(target)).mode & 0x1ff, 0x180);
      expect((await Process.run('chmod', ['0400', target])).exitCode, 0);
      await writeCalendarFile(target, utf8.encode('second'));
      expect((await FileStat.stat(target)).mode & 0x1ff, 0x100);
      expect(await File(target).readAsString(), 'second');
    },
  );

  test('import rejects oversized files, non-regular paths and folded long lines', () async {
    final oversized = path.join(fixture.path, 'large.ics');
    final handle = await File(oversized).open(mode: FileMode.write);
    await handle.truncate(maxCalendarBytes + 1);
    await handle.close();
    await expectLater(
      readCalendarFile(oversized),
      throwsA(isA<CalendarInputLimit>()),
    );

    final fifo = path.join(fixture.path, 'pipe.ics');
    expect((await Process.run('mkfifo', [fifo])).exitCode, 0);
    await expectLater(readCalendarFile(fifo), throwsFormatException);

    final folded = File(path.join(fixture.path, 'folded.ics'));
    await folded.writeAsString(
      'BEGIN:VCALENDAR\r\nSUMMARY:text\r\n${' ${'a' * 1024}\r\n' * 256}END:VCALENDAR\r\n',
    );
    await expectLater(
      readCalendarFile(folded.path),
      throwsA(isA<CalendarInputLimit>()),
    );
  });

  test('the calendar parser bounds component nesting and counts', () {
    expect(
      () => IcalDocument.parse('BEGIN:VITEM\r\n' * 17),
      throwsA(isA<CalendarInputLimit>()),
    );
    expect(
      () => IcalDocument.parse('BEGIN:VITEM\r\nEND:VITEM\r\n' * 16001),
      throwsA(isA<CalendarInputLimit>()),
    );
  });
}
