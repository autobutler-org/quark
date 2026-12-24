import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// Adding a household emoji (#5366): a picture, a name, and what the Quark
/// sees of them.
void main() {
  const pick = ValueKey('add_emoji_pick');
  const name = ValueKey('add_emoji_name');
  const cancel = ValueKey('add_emoji_cancel');
  const submit = ValueKey('add_emoji_submit');

  Widget dialog({
    ImageProvider? image,
    VoidCallback? onPickImage,
    ValueChanged<String>? onSubmit,
    VoidCallback? onCancel,
    String? Function(String)? validator,
    String? error,
    bool isSubmitting = false,
  }) => QuarkAddEmojiDialog(
    image: image,
    onPickImage: onPickImage ?? () {},
    onSubmit: onSubmit ?? (_) {},
    onCancel: onCancel ?? () {},
    validator: validator,
    error: error,
    isSubmitting: isSubmitting,
  );

  bool canSubmit(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byKey(submit)).onPressed != null;

  testBothViewports('asks for both, says what the Quark sees, and previews', (
    tester,
    size,
  ) async {
    await pumpAt(tester, dialog(), size: size);
    expect(find.text('Choose a picture'), findsOneWidget);
    expect(find.text(QuarkAddEmojiDialog.privacyText), findsOneWidget);
    expect(find.byType(ChatHouseholdEmojiImage), findsNothing);
    await expectTapTargetGuidelines(tester);

    await pumpAt(tester, dialog(image: householdPicture), size: size);
    expect(find.text('Choose another picture'), findsOneWidget);
    // Small, in a line of text.
    expect(
      tester.getSize(find.byType(ChatHouseholdEmojiImage)).height,
      lessThan(32),
    );
    expect(tester.takeException(), isNull);
  });

  testLargeText('fits', (tester, size) async {
    await pumpAt(
      tester,
      dialog(image: householdPicture, error: 'That name is taken.'),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });

  testWidgets('submits a name once there is a picture', (tester) async {
    final submitted = <String>[];
    await pumpAt(tester, dialog(onSubmit: submitted.add));
    await tester.enterText(find.byKey(name), 'our-dog');
    await tester.pump();
    expect(canSubmit(tester), isFalse);

    await pumpAt(
      tester,
      dialog(image: householdPicture, onSubmit: submitted.add),
    );
    expect(canSubmit(tester), isTrue);
    await tester.tap(find.byKey(submit));
    expect(submitted, ['our-dog']);
  });

  testWidgets('types a name in lowercase, with a dash for a space', (
    tester,
  ) async {
    await pumpAt(tester, dialog());
    await tester.enterText(find.byKey(name), 'Our dog');
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byKey(name)).controller!.text,
      'our-dog',
    );
  });

  testWidgets('a name the caller refuses holds the button', (tester) async {
    await pumpAt(
      tester,
      dialog(
        image: householdPicture,
        error: 'Older refusal.',
        validator: (name) => name == 'tada' ? 'Pick another name.' : null,
      ),
    );
    expect(find.text('Older refusal.'), findsOneWidget);
    await tester.enterText(find.byKey(name), 'tada');
    await tester.pump();
    expect(find.text('Pick another name.'), findsOneWidget);
    expect(find.text('Older refusal.'), findsNothing);
    expect(canSubmit(tester), isFalse);
  });

  testWidgets('picking and canceling are the caller\'s', (tester) async {
    var picks = 0;
    var cancels = 0;
    await pumpAt(
      tester,
      dialog(onPickImage: () => picks++, onCancel: () => cancels++),
    );
    await tester.tap(find.byKey(pick));
    await tester.tap(find.byKey(cancel));
    expect((picks, cancels), (1, 1));
  });

  testWidgets('everything is off while it is sent', (tester) async {
    await pumpAt(tester, dialog(image: householdPicture, isSubmitting: true));
    expect(canSubmit(tester), isFalse);
    expect(tester.widget<TextButton>(find.byKey(cancel)).onPressed, isNull);
    expect(find.byType(QuarkLoader), findsOneWidget);
  });
}
