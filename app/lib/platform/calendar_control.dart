import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:path/path.dart' as path;

const calendarAppId = 'one.jiri.easycalendar';
const calendarControlName = '$calendarAppId.Control';
final _controlPath = DBusObjectPath('/one/jiri/easycalendar/Control');
const calendarControlTimeout = Duration(seconds: 3);

Future<RandomAccessFile> lockDesktopCache(
  String directory,
  FileLock mode,
) async {
  final lock = await File(path.join(directory, 'desktop-cache.lock'))
      .open(mode: FileMode.append);
  try {
    await lock.lock(mode);
    return lock;
  } catch (_) {
    await lock.close();
    rethrow;
  }
}

DBusRemoteObject calendarControlRemote(DBusClient bus, String owner) =>
    DBusRemoteObject(bus, name: owner, path: _controlPath);
