import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const cancel = ValueKey('photo_edit_cancel');
  const saveCopy = ValueKey('photo_edit_save_copy');
  const save = ValueKey('photo_edit_save');

  bool enabled(WidgetTester tester, Key key) =>
      tester.widget<ButtonStyleButton>(find.byKey(key)).enabled;

  testWidgets('runs Cancel, Save as copy and Save', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      PhotoEditFinishBar(
        hasChanges: true,
        onCancel: () => events.add('cancel'),
        onSaveCopy: () => events.add('copy'),
        onSave: () => events.add('save'),
      ),
      size: narrowViewport,
    );

    await tester.tap(find.byKey(saveCopy));
    await tester.tap(find.byKey(save));
    await tester.tap(find.byKey(cancel));

    expect(events, ['copy', 'save', 'cancel']);
  });

  testBothViewports('names the two saves and fits the row', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PhotoEditFinishBar(
        hasChanges: true,
        isSaving: true,
        onCancel: () {},
        onSaveCopy: () {},
        onSave: () {},
      ),
      size: size,
    );

    expect(find.text('Save'), findsOneWidget);
    expect(find.text('Save as copy'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offers nothing to save until something changed', (tester) async {
    await pumpAt(
      tester,
      PhotoEditFinishBar(
        hasChanges: false,
        onCancel: () {},
        onSaveCopy: () {},
        onSave: () {},
      ),
    );

    expect(enabled(tester, saveCopy), isFalse);
    expect(enabled(tester, save), isFalse);
    expect(enabled(tester, cancel), isTrue);
    expect(find.byType(QuarkLoader), findsNothing);
  });

  testWidgets('disables Save as copy without a handler, keeping Save', (
    tester,
  ) async {
    await pumpAt(
      tester,
      PhotoEditFinishBar(
        hasChanges: true,
        onCancel: () {},
        onSaveCopy: null,
        onSave: () {},
      ),
    );

    expect(enabled(tester, saveCopy), isFalse);
    expect(enabled(tester, save), isTrue);
  });

  testWidgets('holds every button while a save runs', (tester) async {
    await pumpAt(
      tester,
      PhotoEditFinishBar(
        hasChanges: true,
        isSaving: true,
        onCancel: () {},
        onSaveCopy: () {},
        onSave: () {},
      ),
    );

    for (final key in [cancel, saveCopy, save]) {
      expect(enabled(tester, key), isFalse);
    }
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  testWidgets('leaves Save out for a photo that cannot be saved over', (
    tester,
  ) async {
    await pumpAt(
      tester,
      PhotoEditFinishBar(hasChanges: true, onCancel: () {}, onSaveCopy: () {}),
    );

    expect(find.byKey(save), findsNothing);
    expect(enabled(tester, saveCopy), isTrue);
  });
}
