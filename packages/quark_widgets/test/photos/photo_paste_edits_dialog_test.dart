import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget dialog({
    bool asCopies = false,
    ValueChanged<bool>? onAsCopiesChanged,
    VoidCallback? onCancel,
    VoidCallback? onPaste,
  }) => PhotoPasteEditsDialog(
    photoCount: 50,
    asCopies: asCopies,
    onAsCopiesChanged: onAsCopiesChanged ?? (_) {},
    onCancel: onCancel ?? () {},
    onPaste: onPaste ?? () {},
  );

  testBothViewports('says what is pasted and both ways to save, and fits', (
    tester,
    size,
  ) async {
    await pumpAt(tester, dialog(), size: size);
    expect(find.text('Paste edits onto 50 photos'), findsOneWidget);
    expect(find.textContaining('Crop and markup are not pasted'), findsOne);
    for (final key in [
      'photo_paste_edits_over',
      'photo_paste_edits_copies',
      'photo_paste_edits_cancel',
      'photo_paste_edits_paste',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget);
    }
    expect(find.textContaining('reverted on its own'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Save as copies, Cancel and Paste call back', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      dialog(
        onAsCopiesChanged: (value) => events.add('copies $value'),
        onCancel: () => events.add('cancel'),
        onPaste: () => events.add('paste'),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photo_paste_edits_copies')));
    await tester.tap(find.byKey(const ValueKey('photo_paste_edits_cancel')));
    await tester.tap(find.byKey(const ValueKey('photo_paste_edits_paste')));
    expect(events, ['copies true', 'cancel', 'paste']);
  });

  testWidgets('as copies, it says each edit is a new photo', (tester) async {
    await pumpAt(tester, dialog(asCopies: true));
    expect(find.textContaining('saved as a new photo'), findsOneWidget);
  });
}
