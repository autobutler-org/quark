import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

Widget _prompt(
  DisplaySignInStatus status, {
  String? error,
  List<String>? log,
}) => DisplaySignInPrompt(
  status: status,
  error: error,
  onApprove: () => log?.add('approve'),
  onCancel: () => log?.add('cancel'),
  onDone: () => log?.add('done'),
);

void main() {
  testWidgets('asks first, says what the screen can do, and calls back', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(tester, _prompt(DisplaySignInStatus.ready, log: log));

    expect(find.text('Sign in the screen?'), findsOneWidget);
    expect(find.textContaining('show your photo albums'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_approve')));
    await tester.tap(find.byKey(const ValueKey('display_sign_in_cancel')));
    expect(log, ['approve', 'cancel']);
  });

  testWidgets('cannot be tapped twice while the approval is on its way', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(tester, _prompt(DisplaySignInStatus.approving, log: log));

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_approve')));
    await tester.tap(find.byKey(const ValueKey('display_sign_in_cancel')));
    expect(log, isEmpty);
  });

  testWidgets('says it worked, with one way out', (tester) async {
    final log = <String>[];
    await pumpAt(tester, _prompt(DisplaySignInStatus.done, log: log));

    expect(find.text('The screen is signed in'), findsOneWidget);
    expect(find.byKey(const ValueKey('display_sign_in_approve')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_done')));
    expect(log, ['done']);
  });

  testWidgets('shows the error it is given, and closes', (tester) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _prompt(DisplaySignInStatus.failed, error: 'The code ran out.', log: log),
    );

    expect(find.text('The code ran out.'), findsOneWidget);
    expect(find.byKey(const ValueKey('display_sign_in_approve')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('display_sign_in_cancel')));
    expect(log, ['cancel']);
  });

  testBothViewports('fits a phone and a wide window', (tester, size) async {
    for (final status in DisplaySignInStatus.values) {
      await pumpAt(
        tester,
        _prompt(status, error: 'Something went wrong.'),
        size: size,
      );
      expect(tester.takeException(), isNull, reason: '$status');
    }
  });
}
