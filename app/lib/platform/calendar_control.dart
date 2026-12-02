import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:path/path.dart' as path;

const calendarAppId = 'one.jiri.easycalendar';
const calendarControlName = '$calendarAppId.Control';
final _controlPath = DBusObjectPath('/one/jiri/easycalendar/Control');
const calendarControlTimeout = Duration(seconds: 3);

typedef CompareCalendarVisibility = Future<bool> Function(
  String accountKey,
  Uri href,
  bool expected,
  bool visible,
);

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

class CalendarControl extends DBusObject {
  CalendarControl(this.sync, this.compareVisibility) : super(_controlPath);

  final void Function() sync;
  final CompareCalendarVisibility compareVisibility;

  Future<DBusClient> register() async {
    final bus = DBusClient.session();
    try {
      await bus.registerObject(this);
      final result = await bus.requestName(
        calendarControlName,
        flags: {DBusRequestNameFlag.doNotQueue},
      );
      if (result != DBusRequestNameReply.primaryOwner) {
        throw StateError('Calendar control is already registered');
      }
      return bus;
    } catch (_) {
      await bus.close();
      rethrow;
    }
  }

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.interface != calendarControlName) {
      return super.handleMethodCall(methodCall);
    }
    switch (methodCall.name) {
      case 'Sync':
        if (methodCall.signature.value.isNotEmpty) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        sync();
        return DBusMethodSuccessResponse();
      case 'CompareVisibility':
        if (methodCall.signature.value != 'ssbb') {
          return DBusMethodErrorResponse.invalidArgs();
        }
        final [key, href, expected, visible] = methodCall.values;
        try {
          final changed = await compareVisibility(
            key.asString(),
            Uri.parse(href.asString()),
            expected.asBoolean(),
            visible.asBoolean(),
          );
          return DBusMethodSuccessResponse([DBusBoolean(changed)]);
        } catch (_) {
          return DBusMethodErrorResponse.failed();
        }
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
  }
}

DBusRemoteObject calendarControlRemote(DBusClient bus, String owner) =>
    DBusRemoteObject(bus, name: owner, path: _controlPath);
