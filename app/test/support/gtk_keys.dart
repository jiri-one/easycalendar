import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

enum GtkKey {
  controlLeft(
    0x25,
    PhysicalKeyboardKey.controlLeft,
    0xffe3,
    LogicalKeyboardKey.controlLeft,
  ),
  shiftLeft(
    0x32,
    PhysicalKeyboardKey.shiftLeft,
    0xffe1,
    LogicalKeyboardKey.shiftLeft,
  ),
  enQuestion(
    0x3d,
    PhysicalKeyboardKey.slash,
    0x3f,
    LogicalKeyboardKey.question,
  ),
  czQuestion(
    0x3b,
    PhysicalKeyboardKey.comma,
    0x3f,
    LogicalKeyboardKey.question,
  ),
  czSlash(
    0x22,
    PhysicalKeyboardKey.bracketLeft,
    0x2f,
    LogicalKeyboardKey.slash,
  ),
  enEqual(0x15, PhysicalKeyboardKey.equal, 0x3d, LogicalKeyboardKey.equal),
  enPlus(0x15, PhysicalKeyboardKey.equal, 0x2b, LogicalKeyboardKey.add),
  enMinus(0x14, PhysicalKeyboardKey.minus, 0x2d, LogicalKeyboardKey.minus),
  enUnderscore(
    0x14,
    PhysicalKeyboardKey.minus,
    0x5f,
    LogicalKeyboardKey.underscore,
  ),
  zero(
    0x13,
    PhysicalKeyboardKey.digit0,
    0x30,
    LogicalKeyboardKey.digit0,
    layoutGoal: true,
  ),
  enParenRight(
    0x13,
    PhysicalKeyboardKey.digit0,
    0x29,
    LogicalKeyboardKey.digit0,
    layoutGoal: true,
  ),
  czPlus(
    0x0a,
    PhysicalKeyboardKey.digit1,
    0x2b,
    LogicalKeyboardKey.digit1,
    layoutGoal: true,
  ),
  czOne(
    0x0a,
    PhysicalKeyboardKey.digit1,
    0x31,
    LogicalKeyboardKey.digit1,
    layoutGoal: true,
  ),
  czEacute(
    0x13,
    PhysicalKeyboardKey.digit0,
    0xe9,
    LogicalKeyboardKey.digit0,
    layoutGoal: true,
  ),
  czMinus(0x3d, PhysicalKeyboardKey.slash, 0x2d, LogicalKeyboardKey.minus),
  keypadAdd(
    0x56,
    PhysicalKeyboardKey.numpadAdd,
    0xffab,
    LogicalKeyboardKey.numpadAdd,
    character: '+',
  ),
  keypadSubtract(
    0x52,
    PhysicalKeyboardKey.numpadSubtract,
    0xffad,
    LogicalKeyboardKey.numpadSubtract,
    character: '-',
  ),
  keypad0(
    0x5a,
    PhysicalKeyboardKey.numpad0,
    0xffb0,
    LogicalKeyboardKey.numpad0,
    character: '0',
  ),
  delete(0x77, PhysicalKeyboardKey.delete, 0xffff, LogicalKeyboardKey.delete);

  const GtkKey(
    this.scanCode,
    this.physical,
    this.keyval,
    this.logical, {
    this.character,
    this.layoutGoal = false,
  });

  final int scanCode;
  final PhysicalKeyboardKey physical;
  final int keyval;
  final LogicalKeyboardKey logical;
  final String? character;
  final bool layoutGoal;
}

// For Shift+/, sendKeyEvent sends a slash where GTK sends a question mark.
class GtkKeyboard {
  GtkKeyboard(this.tester);

  final WidgetTester tester;
  var _state = 0;

  Future<void> chord(
    GtkKey key, {
    bool control = true,
    bool shift = false,
    int repeats = 0,
    bool settle = true,
  }) async {
    if (control) await _send(GtkKey.controlLeft, down: true);
    if (shift) await _send(GtkKey.shiftLeft, down: true);
    await _send(key, down: true);
    for (var held = 0; held < repeats; held++) {
      await tester.pumpAndSettle();
      await _send(key, down: true, repeat: true);
    }
    await _send(key, down: false);
    if (shift) await _send(GtkKey.shiftLeft, down: false);
    if (control) await _send(GtkKey.controlLeft, down: false);
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> _send(
    GtkKey key, {
    required bool down,
    bool repeat = false,
  }) async {
    final mask = switch (key) {
      GtkKey.controlLeft => 4,
      GtkKey.shiftLeft => 1,
      _ => 0,
    };
    final character =
        key.character ??
        (key.keyval < 0x100 ? String.fromCharCode(key.keyval) : null);
    tester.binding.platformDispatcher.onKeyData!(
      ui.KeyData(
        type: repeat
            ? ui.KeyEventType.repeat
            : down
            ? ui.KeyEventType.down
            : ui.KeyEventType.up,
        physical: key.physical.usbHidUsage,
        logical: key.logical.keyId,
        timeStamp: Duration.zero,
        character: down ? character : null,
        synthesized: false,
      ),
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.keyEvent.name,
      SystemChannels.keyEvent.codec.encodeMessage(<String, Object?>{
        'type': down ? 'keydown' : 'keyup',
        'keymap': 'linux',
        'toolkit': 'gtk',
        'keyCode': key.keyval,
        'scanCode': key.scanCode,
        'modifiers': _state,
        if (character != null) 'unicodeScalarValues': character.runes.first,
        if (key.layoutGoal) 'specifiedLogicalKey': key.logical.keyId,
      }),
      (_) {},
    );
    _state = down ? _state | mask : _state & ~mask;
  }
}
