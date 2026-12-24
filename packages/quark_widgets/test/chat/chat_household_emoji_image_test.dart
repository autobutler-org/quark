import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/household_emoji.dart';
import '../support/pump.dart';

/// A household emoji's picture (#5366).
void main() {
  testBothViewports('is a square of the size asked for', (tester, size) async {
    await pumpAt(
      tester,
      Center(
        child: ChatHouseholdEmojiImage(
          name: 'our-dog',
          image: householdPicture,
          size: 24,
        ),
      ),
      size: size,
    );
    expect(
      tester.getSize(find.byType(ChatHouseholdEmojiImage)),
      const Size.square(24),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a picture that cannot be read shows the name', (tester) async {
    await tester.runAsync(() async {
      await pumpAt(
        tester,
        Center(
          child: ChatHouseholdEmojiImage(
            name: 'our-dog',
            image: MemoryImage(Uint8List.fromList([1, 2, 3])),
            size: 24,
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(find.text(':our-dog:'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
