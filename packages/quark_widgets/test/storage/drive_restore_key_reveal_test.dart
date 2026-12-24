import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The dialog asks for the password first and lists the words only once the
/// caller has them.
void main() {
  const words = [
    'abandon',
    'ability',
    'able',
    'about',
    'above',
    'absent',
    'absorb',
    'abstract',
    'absurd',
    'abuse',
    'access',
    'accident',
    'account',
    'accuse',
    'achieve',
    'acid',
  ];

  testWidgets('asks for the password and sends it out', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      DriveRestoreKeyReveal(
        error: 'That password is not right. Try again.',
        onSubmit: (password) => events.add('submit $password'),
        onClose: () => events.add('close'),
      ),
    );

    expect(find.text('That password is not right. Try again.'), findsOne);
    expect(
      find.byKey(const ValueKey('drive_restore_reveal_word_1')),
      findsNothing,
    );
    var submit = tester.widget<FilledButton>(
      find.byKey(const ValueKey('drive_restore_reveal_submit')),
    );
    expect(submit.onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('drive_restore_reveal_password')),
      'hunter2',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drive_restore_reveal_submit')));
    await tester.tap(find.byKey(const ValueKey('drive_restore_reveal_close')));
    expect(events, ['submit hunter2', 'close']);
  });

  testWidgets('working disables the form', (tester) async {
    await pumpAt(
      tester,
      DriveRestoreKeyReveal(
        isWorking: true,
        onSubmit: (_) => fail('a working dialog does not submit'),
        onClose: () => fail('a working dialog does not close'),
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    final close = tester.widget<TextButton>(
      find.byKey(const ValueKey('drive_restore_reveal_close')),
    );
    expect(close.onPressed, isNull);
  });

  testBothViewports('lists the words in order with no password field', (
    tester,
    size,
  ) async {
    var closed = 0;
    await pumpAt(
      tester,
      DriveRestoreKeyReveal(
        words: words,
        onSubmit: (_) {},
        onClose: () => closed++,
      ),
      size: size,
    );

    expect(find.text('1. abandon'), findsOneWidget);
    expect(find.text('16. acid'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('drive_restore_reveal_password')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('drive_restore_reveal_submit')),
      findsNothing,
    );
    expect(find.text('Done'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);

    await tester.tap(find.byKey(const ValueKey('drive_restore_reveal_close')));
    expect(closed, 1);
  });
}
