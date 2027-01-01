import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('lays out at narrow and wide viewports', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      VaultBiometricPrompt(
        error: "Couldn't check your face or fingerprint.",
        onUnlock: () {},
        onUsePassword: () {},
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('vault_biometric_prompt')),
      findsOneWidget,
    );
    expect(find.text('Your vault is locked'), findsOneWidget);
    expect(
      find.text("Couldn't check your face or fingerprint."),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('vault_biometric_unlock')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('vault_biometric_use_password')),
      findsOneWidget,
    );
    expect(find.text('Use Quark password instead'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('invokes unlock and password fallback callbacks', (tester) async {
    var unlocks = 0;
    var fallbacks = 0;
    await pumpAt(
      tester,
      VaultBiometricPrompt(
        onUnlock: () => unlocks++,
        onUsePassword: () => fallbacks++,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('vault_biometric_unlock')));
    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_use_password')),
    );
    await tester.pump();

    expect(unlocks, 1);
    expect(fallbacks, 1);
  });

  testWidgets('disables buttons and shows loader while busy', (tester) async {
    var unlocks = 0;
    var fallbacks = 0;
    await pumpAt(
      tester,
      VaultBiometricPrompt(
        isBusy: true,
        onUnlock: () => unlocks++,
        onUsePassword: () => fallbacks++,
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vault_biometric_unlock')));
    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_use_password')),
    );
    await tester.pump();

    expect(unlocks, 0);
    expect(fallbacks, 0);
  });
}
