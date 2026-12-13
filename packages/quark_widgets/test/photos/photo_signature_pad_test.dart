import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const area = ValueKey('photo_signature_pad_area');
  const save = ValueKey('photo_signature_pad_save');
  const clear = ValueKey('photo_signature_pad_clear');

  Widget build({
    ValueChanged<PhotoMarkupSignature>? onSave,
    VoidCallback? onCancel,
    bool isSaving = false,
    String? error,
  }) => PhotoSignaturePad(
    onSave: onSave ?? (_) {},
    onCancel: onCancel ?? () {},
    isSaving: isSaving,
    error: error,
  );

  bool enabled(WidgetTester tester, Key key) =>
      tester.widget<ButtonStyleButton>(find.byKey(key)).onPressed != null;

  Future<void> sign(WidgetTester tester) async {
    final center = tester.getCenter(find.byKey(area));
    final gesture = await tester.startGesture(center - const Offset(60, 0));
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(Offset(10, i.isEven ? 6 : -6));
    }
    await gesture.up();
    await tester.pump();
  }

  testBothViewports('draws strokes and saves them in fractions of the box', (
    tester,
    size,
  ) async {
    final saved = <PhotoMarkupSignature>[];
    await pumpAt(tester, build(onSave: saved.add), size: size);
    expect(find.text('Draw your signature'), findsOne);
    expect(enabled(tester, save), isFalse);

    await sign(tester);
    await tester.tap(find.byKey(area));
    await tester.pump();
    expect(enabled(tester, save), isTrue);
    await tester.tap(find.byKey(save));

    final signature = saved.single;
    expect(signature.aspect, PhotoMarkupSignature.padAspect);
    expect(signature.strokes, hasLength(2));
    expect(signature.strokes.first.length, greaterThan(3));
    expect(signature.strokes.last, hasLength(1));
    for (final p in signature.strokes.expand((s) => s)) {
      expect(p.dx, inInclusiveRange(0, 1));
      expect(p.dy, inInclusiveRange(0, 1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('Clear wipes the pad', (tester) async {
    await pumpAt(tester, build());
    expect(enabled(tester, clear), isFalse);
    await sign(tester);
    expect(enabled(tester, clear), isTrue);
    await tester.tap(find.byKey(clear));
    await tester.pump();
    expect(enabled(tester, save), isFalse);
  });

  testWidgets('Cancel calls back', (tester) async {
    var canceled = 0;
    await pumpAt(tester, build(onCancel: () => canceled++));
    await tester.tap(find.byKey(const ValueKey('photo_signature_pad_cancel')));
    expect(canceled, 1);
  });

  testBothViewports('saving disables every button and shows the error', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      build(isSaving: true, error: "Couldn't save your signature."),
      size: size,
    );
    for (final key in [
      save,
      clear,
      const ValueKey('photo_signature_pad_cancel'),
    ]) {
      expect(enabled(tester, key), isFalse);
    }
    expect(find.byType(QuarkLoader), findsOne);
    expect(find.text("Couldn't save your signature."), findsOne);
    expect(tester.takeException(), isNull);
  });
}
