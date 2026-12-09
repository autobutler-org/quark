import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('shows undo, redo and Show original, and fits', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PhotoEditHistoryBar(
        onUndo: () {},
        onRedo: null,
        showingOriginal: false,
        onShowOriginalChanged: (_) {},
      ),
      size: size,
    );
    for (final key in [
      'photo_edit_undo',
      'photo_edit_redo',
      'photo_edit_show_original',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }
    expect(find.byTooltip('Show original'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('undo and redo call back, and a null one is disabled', (
    tester,
  ) async {
    var undone = 0;
    await pumpAt(
      tester,
      PhotoEditHistoryBar(
        onUndo: () => undone++,
        onRedo: null,
        showingOriginal: false,
        onShowOriginalChanged: (_) {},
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_edit_undo')));
    await tester.tap(find.byKey(const ValueKey('photo_edit_redo')));
    expect(undone, 1);
  });

  testWidgets('a tap toggles the original', (tester) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      PhotoEditHistoryBar(
        onUndo: null,
        onRedo: null,
        showingOriginal: true,
        onShowOriginalChanged: changes.add,
      ),
    );
    expect(find.byTooltip('Show the edit'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_edit_show_original')));
    expect(changes, [false]);
  });

  testWidgets('pressing and holding shows the original until let go', (
    tester,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      PhotoEditHistoryBar(
        onUndo: null,
        onRedo: null,
        showingOriginal: false,
        onShowOriginalChanged: changes.add,
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('photo_edit_show_original'))),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    expect(changes, [true]);
    await gesture.up();
    await tester.pump();
    expect(changes, [true, false]);
  });
}
