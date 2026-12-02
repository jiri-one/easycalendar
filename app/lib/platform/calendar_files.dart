import 'dart:io';

import 'package:path/path.dart' as path;

Future<void> writeCalendarFile(
  String target,
  List<int> bytes, {
  bool replace = true,
}) async {
  final staging = await Directory(path.dirname(target))
      .createTemp('.easycalendar-');
  try {
    final file = File(path.join(staging.path, 'export.ics'));
    await file.writeAsBytes(bytes, flush: true);
    final previous = await FileStat.stat(target);
    final mode = previous.type == FileSystemEntityType.file
        ? previous.mode & 0x180
        : 0x180;
    final chmod = await Process.run('chmod', [
      mode.toRadixString(8),
      file.path,
    ]);
    if (chmod.exitCode != 0) {
      throw const FileSystemException('Cannot secure calendar file');
    }
    if (replace) {
      await file.rename(target);
    } else {
      final result = await Process.run('ln', ['-T', '--', file.path, target]);
      if (result.exitCode != 0) {
        throw const FileSystemException('Cannot write a new calendar file');
      }
    }
  } finally {
    await staging.delete(recursive: true);
  }
}
