import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const field = ValueKey('photo_markup_text_field');
  const submit = ValueKey('photo_markup_text_submit');

  Widget build({
    String initialText = '',
    ValueChanged<String>? onSubmit,
    VoidCallback? onCancel,
  }) => PhotoMarkupTextDialog(
    initialText: initialText,
    onSubmit: onSubmit ?? (_) {},
    onCancel: onCancel ?? () {},
  );

  VoidCallback? submitPressed(WidgetTester tester) =>
      tester.widget<ButtonStyleButton>(find.byKey(submit)).onPressed;

  testBothViewports('a new box takes lines of text once it says something', (
    tester,
    size,
  ) async {
    final submitted = <String>[];
    await pumpAt(tester, build(onSubmit: submitted.add), size: size);
    expect(find.text('Add text'), findsOne);
    expect(submitPressed(tester), isNull);

    await tester.enterText(find.byKey(field), '  ');
    await tester.pump();
    expect(submitPressed(tester), isNull);

    await tester.enterText(find.byKey(field), 'Front door\nBack gate');
    await tester.pump();
    await tester.tap(find.byKey(submit));
    expect(submitted, ['Front door\nBack gate']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the field drops what Go Regular cannot draw', (tester) async {
    await pumpAt(tester, build());
    await tester.enterText(find.byKey(field), 'Hi 🙂\tthere');
    await tester.pump();
    final text = tester.widget<TextField>(find.byKey(field)).controller!.text;
    expect(text, 'Hi  there');
  });

  testWidgets('clearing a box that exists offers to remove it', (tester) async {
    final submitted = <String>[];
    var canceled = 0;
    await pumpAt(
      tester,
      build(
        initialText: 'Door',
        onSubmit: submitted.add,
        onCancel: () => canceled++,
      ),
    );
    expect(find.text('Change text'), findsOne);
    expect(find.text('Done'), findsOne);
    await tester.enterText(find.byKey(field), '');
    await tester.pump();
    expect(find.text('Remove'), findsOne);
    await tester.tap(find.byKey(submit));
    expect(submitted, ['']);

    await tester.tap(find.byKey(const ValueKey('photo_markup_text_cancel')));
    expect(canceled, 1);
  });
}
