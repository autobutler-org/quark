import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/pages/vault_page.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_vault.dart';
import '../support/fake_vault_biometric_keystore.dart';
import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/text_scale.dart';

const _password = 'correct horse battery staple';

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late FakeVaultBiometricKeystore keystore;
  late ValueNotifier<String?> session;

  final accountKey = vaultBiometricAccountKey(
    host: 'https://quark.local',
    username: 'ada',
  )!;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault()..loginAuthKey = fakeLoginAuthKey(crypto, _password);
    keystore = FakeVaultBiometricKeystore(available: true);
    session = ValueNotifier('token');
  });

  VaultController makeController() => server.controller(
    crypto,
    session: session,
    biometricKeystore: keystore,
    accountKey: () => accountKey,
    isSignedIn: () => session.value != null,
  );

  Future<VaultController> pumpUnlocked(WidgetTester tester) async {
    final vault = makeController();
    addTearDown(vault.dispose);
    await vault.signedIn(password: _password, authSalt: fakeVaultSalt);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: VaultPage(controller: vault),
      ),
    );
    await tester.pumpAndSettle();
    return vault;
  }

  /// Seeds a vault with a recovery phrase wrap so the phrase banner doesn't
  /// supersede the biometric offer banner, plus one login entry.
  Future<void> seed({bool enableBiometrics = false}) async {
    final setup = makeController();
    await setup.load();
    await setup.setUp(_password, phrase: 'apple-bread-cloud');
    await setup.save(
      const VaultItemData(
        kind: VaultItemKind.entry,
        name: 'Bank of Somewhere',
        url: 'https://bank.example/login',
        username: 'ada@example.com',
        password: 'hunter22-hunter22',
      ),
    );
    if (enableBiometrics) {
      expect(await setup.enableBiometricUnlock(), isTrue);
    }
    setup.dispose();
  }

  testWidgets('offers biometric autofill on unlocked vault and turns it on '
      'and off from the More menu without a lock screen (#6119)', (
    tester,
  ) async {
    setViewport(tester, narrowViewport);
    await seed();
    final vault = await pumpUnlocked(tester);

    expect(vault.status, VaultStatus.unlocked);
    expect(find.byKey(const ValueKey('vault_lock')), findsNothing);
    expect(find.byKey(const ValueKey('vault_biometric_offer')), findsOneWidget);
    expect(
      find.text(
        'Use your face or fingerprint to fill passwords in other apps on this '
        'device.',
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_offer_enable')),
    );
    await tester.pumpAndSettle();

    expect(vault.biometricEnabled, isTrue);
    expect(keystore.stored, isNotEmpty);
    expect(find.byKey(const ValueKey('vault_biometric_offer')), findsNothing);

    // Turn off from the phone More menu.
    await tester.tap(find.byKey(const ValueKey('vault_export')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('vault_biometric_toggle')));
    await tester.pumpAndSettle();

    expect(vault.biometricEnabled, isFalse);
    expect(keystore.stored, isEmpty);
  });

  testWidgets('dismissing biometric autofill offer hides banner', (
    tester,
  ) async {
    setViewport(tester, narrowViewport);
    await seed();
    await pumpUnlocked(tester);

    expect(find.byKey(const ValueKey('vault_biometric_offer')), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_offer_dismiss')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('vault_biometric_offer')), findsNothing);
  });

  testLargeText(
    'biometric autofill offer banner lays out and meets tap target guidelines',
    (tester, _) async {
      await seed();
      await pumpUnlocked(tester);

      expect(
        find.byKey(const ValueKey('vault_biometric_offer')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );
}
