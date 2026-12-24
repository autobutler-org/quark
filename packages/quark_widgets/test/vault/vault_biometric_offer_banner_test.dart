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
      VaultBiometricOfferBanner(onEnable: () {}, onDismiss: () {}),
      size: size,
    );

    expect(find.byKey(const ValueKey('vault_biometric_offer')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('vault_biometric_offer_enable')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('vault_biometric_offer_dismiss')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('invokes enable and dismiss callbacks', (tester) async {
    var enabled = 0;
    var dismissed = 0;
    await pumpAt(
      tester,
      VaultBiometricOfferBanner(
        onEnable: () => enabled++,
        onDismiss: () => dismissed++,
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_offer_enable')),
    );
    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_offer_dismiss')),
    );
    await tester.pump();

    expect(enabled, 1);
    expect(dismissed, 1);
  });

  testWidgets('disables buttons and shows loader while busy', (tester) async {
    var enabled = 0;
    var dismissed = 0;
    await pumpAt(
      tester,
      VaultBiometricOfferBanner(
        isBusy: true,
        onEnable: () => enabled++,
        onDismiss: () => dismissed++,
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_offer_enable')),
    );
    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_offer_dismiss')),
    );
    await tester.pump();

    expect(enabled, 0);
    expect(dismissed, 0);
  });
}
