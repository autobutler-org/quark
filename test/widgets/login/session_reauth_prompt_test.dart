import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/login/session_reauth_prompt.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/text_scale.dart';

void main() {
  testWidgets('submits typed password once, clears field, and surfaces errors '
      'and Sign out fallback', (tester) async {
    setViewport(tester, const Size(1280, 800));
    final submitted = <String>[];
    var signedOut = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: SessionReauthPrompt(
            onUnlock: (password) async {
              submitted.add(password);
              if (password != 'correct-password') {
                throw const MessageException(Errors.incorrectPassword);
              }
            },
            onSignOut: () async {
              signedOut++;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      'wrong-password',
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();

    expect(submitted, ['wrong-password']);
    expect(find.text(Errors.incorrectPassword), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('vault_password_field')))
          .controller!
          .text,
      isEmpty,
    );

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      'correct-password',
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();
    expect(submitted, ['wrong-password', 'correct-password']);
    expect(find.text(Errors.incorrectPassword), findsNothing);

    await tester.tap(find.byKey(const ValueKey('vault_password_secondary')));
    await tester.pumpAndSettle();
    expect(signedOut, 1);
  });

  testLargeText(
    'SessionReauthPrompt lays out and meets tap target guidelines',
    (tester, _) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: SessionReauthPrompt(
              onUnlock: (_) async {},
              onSignOut: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );
}
