import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testWidgets('maps Ctrl/Cmd+Z, Ctrl/Cmd+Shift+Z and backslash', (
    tester,
  ) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      PhotoEditShortcuts(
        onUndo: () => calls.add('undo'),
        onRedo: () => calls.add('redo'),
        onToggleOriginal: () => calls.add('original'),
        child: const SizedBox.expand(),
      ),
    );
    await tester.pump();

    Future<void> chord(List<LogicalKeyboardKey> modifiers) async {
      for (final m in modifiers) {
        await tester.sendKeyDownEvent(m);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      for (final m in modifiers.reversed) {
        await tester.sendKeyUpEvent(m);
      }
    }

    await chord([LogicalKeyboardKey.controlLeft]);
    await chord([LogicalKeyboardKey.metaLeft]);
    await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft]);
    await chord([LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.shiftLeft]);
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    expect(calls, ['undo', 'undo', 'redo', 'redo', 'original']);
  });

  testWidgets('a null callback leaves its keys alone', (tester) async {
    await pumpAt(tester, const PhotoEditShortcuts(child: SizedBox.expand()));
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    expect(tester.takeException(), isNull);
  });
}
