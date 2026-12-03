import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:path/path.dart' as path;

import '../core/calendar.dart';
import '../data/cache.dart';

const calendarAppId = 'one.jiri.easycalendar';
const calendarControlName = '$calendarAppId.Control';
final _controlPath = DBusObjectPath('/one/jiri/easycalendar/Control');
const calendarControlTimeout = Duration(seconds: 3);
const reminderAppId = '$calendarAppId.Reminders';
const reminderControlName = '$reminderAppId.Control';
const reminderControlPath = '/one/jiri/easycalendar/Reminders/Control';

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

enum CalendarControlStatus { requested, closed, unavailable }

Future<CalendarControlStatus> notifyCalendarWindow() =>
    _notify(calendarAppId, _controlPath, calendarControlName, 'Sync');

Future<CalendarControlStatus> notifyReminders() => _notify(
  reminderAppId,
  DBusObjectPath(reminderControlPath),
  reminderControlName,
  'Sync',
);

Future<void> stopReminders() async {
  final bus = DBusClient.session();
  StreamSubscription<DBusNameOwnerChangedEvent>? subscription;
  try {
    final owner = await bus
        .getNameOwner(reminderAppId)
        .timeout(calendarControlTimeout);
    if (owner == null) return;
    final stopped = Completer<void>();
    subscription = bus.nameOwnerChanged.listen((event) {
      if (event.name == reminderAppId && event.oldOwner == owner) {
        stopped.complete();
      }
    });
    final remote = DBusRemoteObject(
      bus,
      name: owner,
      path: DBusObjectPath(reminderControlPath),
    );
    await remote
        .callMethod(reminderControlName, 'Quit', [], noAutoStart: true)
        .timeout(calendarControlTimeout);
    if (await bus.getNameOwner(reminderAppId).timeout(calendarControlTimeout) ==
        owner) {
      await stopped.future.timeout(const Duration(seconds: 15));
    }
  } on Exception {
    return;
  } finally {
    await subscription?.cancel();
    await bus.close();
  }
}

Future<CalendarControlStatus> _notify(
  String name,
  DBusObjectPath path,
  String interface,
  String method,
) async {
  final bus = DBusClient.session();
  try {
    final owner = await bus.getNameOwner(name).timeout(calendarControlTimeout);
    if (owner == null) return CalendarControlStatus.closed;
    await DBusRemoteObject(bus, name: owner, path: path)
        .callMethod(interface, method, [], noAutoStart: true)
        .timeout(calendarControlTimeout);
    return CalendarControlStatus.requested;
  } catch (_) {
    return CalendarControlStatus.unavailable;
  } finally {
    await bus.close();
  }
}

enum DesktopControlFailure implements Exception { starting, unavailable }

class LinuxCalendarControl {
  const LinuxCalendarControl(this.directory);

  final String directory;

  Future<bool> compareVisibility(
    Account account,
    Uri href,
    bool expected,
    bool visible,
  ) async {
    final bus = DBusClient.session();
    try {
      final owner = await bus
          .getNameOwner(calendarAppId)
          .timeout(calendarControlTimeout);
      if (owner != null) {
        final response = await calendarControlRemote(bus, owner)
            .callMethod(
              calendarControlName,
              'CompareVisibility',
              [
                DBusString(account.secretKey),
                DBusString(href.toString()),
                DBusBoolean(expected),
                DBusBoolean(visible),
              ],
              replySignature: DBusSignature('b'),
              noAutoStart: true,
            )
            .timeout(calendarControlTimeout);
        return response.returnValues.single.asBoolean();
      }
      final lock = await lockDesktopCache(directory, FileLock.exclusive);
      final bool changed;
      try {
        if (await bus
            .nameHasOwner(calendarAppId)
            .timeout(calendarControlTimeout)) {
          throw DesktopControlFailure.starting;
        }
        final cache = await CalendarCache.openLocalSettings(
          path.join(directory, 'calendar.sqlite'),
        );
        try {
          changed = await cache.compareVisibility(
            account.secretKey,
            href,
            expected,
            visible,
          );
        } finally {
          await cache.close();
        }
      } finally {
        await lock.close();
      }
      if (changed) unawaited(notifyCalendarWindow());
      return changed;
    } on DesktopControlFailure {
      rethrow;
    } catch (_) {
      throw DesktopControlFailure.unavailable;
    } finally {
      await bus.close();
    }
  }
}
