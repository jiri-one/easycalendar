import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

class DesktopWindow {
  static Future<DesktopWindow?> initialize() async {
    if (kIsWeb ||
        !{
          TargetPlatform.linux,
          TargetPlatform.windows,
          TargetPlatform.macOS,
        }.contains(defaultTargetPlatform)) {
      return null;
    }
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        title: 'EasyCalendar',
        minimumSize: Size(640, 480),
        titleBarStyle: TitleBarStyle.hidden,
        windowButtonVisibility: false,
      ),
    );
    await windowManager.setPreventClose(true);
    return DesktopWindow();
  }

  Future<bool> Function()? flushPendingDeletes;
  // A guard that returns false keeps the window open.
  final closeGuards = <Future<bool> Function()>{};
  final _writes = <Future<bool>>{};
  bool _closing = false;

  Future<T> trackWrite<T>(Future<T> write) {
    final completion = write.then((_) => true, onError: (Object _) => false);
    _writes.add(completion);
    unawaited(completion.then((_) => _writes.remove(completion)));
    return write;
  }

  Future<void> finishClosing() async {
    if (_closing) return;
    _closing = true;
    var destroyed = false;
    try {
      for (final guard in closeGuards.toList()) {
        if (!await guard()) return;
      }
      final writes = {..._writes};
      while (true) {
        if (!(await flushPendingDeletes?.call() ?? true)) return;
        writes.addAll(_writes);
        if (writes.isEmpty) break;
        if ((await Future.wait(writes)).contains(false)) return;
        writes.clear();
      }
      await windowManager.destroy();
      destroyed = true;
    } finally {
      if (!destroyed) _closing = false;
    }
  }
}
