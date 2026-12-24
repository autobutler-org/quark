import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/pages/vault_page.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_biometric_keystore.dart';
import 'package:quark/utils/error_text.dart';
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

  Future<VaultController> pump(WidgetTester tester) async {
    final vault = makeController();
    addTearDown(vault.dispose);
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

  testWidgets('offers biometric unlock after password unlock and turns it on', (
    tester,
  ) async {
    setViewport(tester, narrowViewport);
    await seed();
    final vault = await pump(tester);

    await tester.enterText(
      find.byKey(const ValueKey('vault_password_field')),
      _password,
    );
    await tester.tap(find.byKey(const ValueKey('vault_password_submit')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('vault_biometric_offer')), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_offer_enable')),
    );
    await tester.pumpAndSettle();

    expect(vault.biometricEnabled, isTrue);
    expect(keystore.stored, isNotEmpty);
    expect(find.byKey(const ValueKey('vault_biometric_offer')), findsNothing);
    vault.lock();
  });

  testWidgets(
    'opens automatically with biometrics without asking for password',
    (tester) async {
      setViewport(tester, narrowViewport);
      await seed(enableBiometrics: true);

      final vault = await pump(tester);

      expect(vault.status, VaultStatus.unlocked);
      expect(find.text('Bank of Somewhere'), findsOneWidget);
      expect(find.byKey(const ValueKey('vault_password_field')), findsNothing);
      expect(keystore.loadCalls, 1);
      vault.lock();
    },
  );

  testWidgets('canceling biometrics shows calm prompt and password fallback', (
    tester,
  ) async {
    setViewport(tester, narrowViewport);
    await seed(enableBiometrics: true);
    keystore.failLoadWith = VaultBiometricFailureReason.canceled;

    await pump(tester);

    expect(
      find.byKey(const ValueKey('vault_biometric_prompt')),
      findsOneWidget,
    );
    expect(find.text(Errors.vaultBiometricFailed), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('vault_biometric_use_password')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('vault_password_field')), findsOneWidget);
  });

  testWidgets('enrollment change falls back to password with plain notice', (
    tester,
  ) async {
    setViewport(tester, narrowViewport);
    await seed(enableBiometrics: true);
    keystore.failLoadWith = VaultBiometricFailureReason.invalidated;

    await pump(tester);

    expect(find.byKey(const ValueKey('vault_password_field')), findsOneWidget);
    expect(find.text(Errors.vaultBiometricChanged), findsOneWidget);
    expect(keystore.stored, isEmpty);
  });

  testWidgets('manual lock stays locked until user taps Unlock, and More menu '
      'turns biometric unlock off', (tester) async {
    setViewport(tester, narrowViewport);
    await seed(enableBiometrics: true);

    final vault = await pump(tester);
    expect(vault.status, VaultStatus.unlocked);
    expect(keystore.loadCalls, 1);

    await tester.tap(find.byKey(const ValueKey('vault_lock')));
    await tester.pumpAndSettle();

    expect(vault.status, VaultStatus.locked);
    expect(
      find.byKey(const ValueKey('vault_biometric_prompt')),
      findsOneWidget,
    );
    // Did not immediately auto-prompt again after manual lock.
    expect(keystore.loadCalls, 1);

    await tester.tap(find.byKey(const ValueKey('vault_biometric_unlock')));
    await tester.pumpAndSettle();
    expect(vault.status, VaultStatus.unlocked);
    expect(keystore.loadCalls, 2);

    // Turn off from the phone More menu.
    await tester.tap(find.byKey(const ValueKey('vault_export')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('vault_biometric_toggle')));
    await tester.pumpAndSettle();

    expect(vault.biometricEnabled, isFalse);
    expect(keystore.stored, isEmpty);
    vault.lock();
  });

  testLargeText('biometric prompt lays out and meets tap target guidelines', (
    tester,
    _,
  ) async {
    await seed(enableBiometrics: true);
    keystore.failLoadWith = VaultBiometricFailureReason.canceled;

    await pump(tester);

    expect(
      find.byKey(const ValueKey('vault_biometric_prompt')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });
}
