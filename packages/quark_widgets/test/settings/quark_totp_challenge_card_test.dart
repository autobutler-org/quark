import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'QuarkTotpChallengeCard renders cleanly and meets tap target guidelines',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: QuarkTotpChallengeCard(
                username: 'alice',
                onSubmit: (_) {},
                onBack: () {},
                onRecover: () {},
              ),
            ),
          ),
        ),
        size: size,
      );

      expect(find.text('Two-factor authentication'), findsOneWidget);
      expect(find.textContaining('alice'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('QuarkTotpChallengeCard validates 6 digits and fires callbacks', (
    tester,
  ) async {
    String? submitted;
    var backed = false;
    var recovered = false;

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: QuarkTotpChallengeCard(
            username: 'alice',
            onSubmit: (code) => submitted = code,
            onBack: () => backed = true,
            onRecover: () => recovered = true,
          ),
        ),
      ),
    );

    final submitButton = find.byKey(const ValueKey('totp_challenge_submit'));
    expect(tester.widget<FilledButton>(submitButton).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('totp_challenge_code_field')),
      '654321',
    );
    await tester.pump();
    await tester.tap(submitButton);
    await tester.pump();
    expect(submitted, '654321');

    await tester.tap(find.byKey(const ValueKey('totp_challenge_back')));
    await tester.pump();
    expect(backed, isTrue);

    await tester.tap(find.byKey(const ValueKey('totp_challenge_recover')));
    await tester.pump();
    expect(recovered, isTrue);
  });

  testWidgets('QuarkTotpChallengeCard shows error and loading state', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: QuarkTotpChallengeCard(
            username: 'alice',
            isLoading: true,
            error: 'Invalid authenticator code.',
            onSubmit: (_) {},
            onBack: () {},
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('totp_challenge_error')), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('totp_challenge_recover')), findsNothing);
  });
}
