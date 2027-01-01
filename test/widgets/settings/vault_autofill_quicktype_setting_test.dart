import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/vault_autofill_quicktype_controller.dart';
import 'package:quark/controllers/vault_controller.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_autofill_quicktype.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/settings_apps_tab.dart';
import 'package:quark/widgets/settings/vault_autofill_quicktype_setting.dart';

import '../../support/fake_vault.dart';
import '../../support/pump.dart';

const _password = 'correct horse battery staple';
const _accountKey =
    'acct_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  late AccountCrypto crypto;

  setUpAll(() async => crypto = await AccountCrypto.load());

  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  Future<
    ({
      VaultController vault,
      VaultAutofillQuickTypeController quickType,
      List<VaultAutofillQuickTypeIdentity> stored,
      void Function(bool) setExtensionAvailable,
      void Function(bool) setProviderEnabled,
      void Function(bool) setFailReplace,
      void Function(bool) setFailRemove,
    })
  >
  buildHarness({
    bool supported = true,
    bool extensionAvailable = true,
    bool unlockVault = true,
    bool providerEnabled = true,
  }) async {
    final server = FakeVault()
      ..loginAuthKey = fakeLoginAuthKey(crypto, _password);
    final session = ValueNotifier<String?>('token');
    final vault = server.controller(
      crypto,
      session: session,
      accountKey: () => _accountKey,
      isSignedIn: () => session.value != null,
    );
    await vault.load();
    await vault.setUp(_password);
    await vault.save(
      const VaultItemData(
        kind: VaultItemKind.entry,
        name: 'Example',
        url: 'https://example.com',
        username: 'grace',
        password: 'secret',
      ),
    );
    if (!unlockVault) vault.lock();

    var optIn = false;
    var extAvailable = extensionAvailable;
    var providerOn = providerEnabled;
    var failReplace = false;
    var failRemove = false;
    final stored = <VaultAutofillQuickTypeIdentity>[];

    final quickType = VaultAutofillQuickTypeController(
      supported: supported,
      isExtensionAvailable: () async => supported && extAvailable,
      readOptIn: () async => optIn,
      writeOptIn: (v) async => optIn = v,
      isProviderEnabled: () async => providerOn,
      replaceIdentities: (next) async {
        if (failReplace) throw Exception('raw_internal_error_42');
        if (!providerOn) return false;
        stored
          ..clear()
          ..addAll(next);
        return true;
      },
      removeAllIdentities: () async {
        if (failRemove) throw Exception('raw_clear_error_99');
        stored.clear();
      },
      accountKey: () async => _accountKey,
    );
    quickType.start(session: session, vault: vault);

    addTearDown(() {
      quickType.dispose();
      vault.dispose();
      session.dispose();
    });

    return (
      vault: vault,
      quickType: quickType,
      stored: stored,
      setExtensionAvailable: (v) => extAvailable = v,
      setProviderEnabled: (v) => providerOn = v,
      setFailReplace: (v) => failReplace = v,
      setFailRemove: (v) => failRemove = v,
    );
  }

  testWidgets(
    'hides itself on iOS when CredentialProvider extension is unavailable',
    (tester) async {
      final h = await buildHarness(extensionAvailable: false);

      await tester.pumpWidget(
        wrap(VaultAutofillQuickTypeSetting(controller: h.quickType)),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
        findsNothing,
      );
      expect(find.text('Password autofill'), findsNothing);

      h.setExtensionAvailable(true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
        findsOneWidget,
      );
    },
  );

  testWidgets('hides itself off iOS', (tester) async {
    final h = await buildHarness(supported: false);

    await tester.pumpWidget(
      wrap(VaultAutofillQuickTypeSetting(controller: h.quickType)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
      findsNothing,
    );
    expect(find.text('Password autofill'), findsNothing);
  });

  testBothViewports(
    'renders off by default with plain wording and toggles on/off',
    (tester, size) async {
      final h = await buildHarness();

      await tester.pumpWidget(
        wrap(VaultAutofillQuickTypeSetting(controller: h.quickType)),
      );
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(
        const ValueKey('settings_vault_autofill_quicktype_toggle'),
      );
      expect(toggleFinder, findsOneWidget);
      expect(find.text('Show my logins above the keyboard'), findsOneWidget);
      expect(
        find.textContaining('Passwords stay locked until you confirm'),
        findsOneWidget,
      );
      expect(
        find.textContaining('iOS stores sites and usernames unencrypted'),
        findsOneWidget,
      );
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      expect(h.stored, isEmpty);

      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      expect(h.stored, hasLength(1));

      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      expect(h.stored, isEmpty);
    },
  );

  testWidgets('guides user to iPhone Settings when provider is disabled and '
      'syncs on app resume', (tester) async {
    final h = await buildHarness(providerEnabled: false);

    await tester.pumpWidget(
      wrap(VaultAutofillQuickTypeSetting(controller: h.quickType)),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        VaultAutofillQuickTypeSetting.enableInPhoneSettingsHint,
      ),
      findsOneWidget,
    );
    expect(h.stored, isEmpty);

    h.setProviderEnabled(true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        VaultAutofillQuickTypeSetting.enableInPhoneSettingsHint,
      ),
      findsNothing,
    );
    expect(h.stored, hasLength(1));
  });

  testWidgets('guides user to unlock Vault once when turned on while locked', (
    tester,
  ) async {
    final h = await buildHarness(unlockVault: false);

    await tester.pumpWidget(
      wrap(VaultAutofillQuickTypeSetting(controller: h.quickType)),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining(VaultAutofillQuickTypeSetting.unlockVaultHint),
      findsOneWidget,
    );

    await h.vault.unlock(_password);
    await tester.pumpAndSettle();

    expect(
      find.textContaining(VaultAutofillQuickTypeSetting.unlockVaultHint),
      findsNothing,
    );
    expect(h.stored, hasLength(1));
  });

  testWidgets('shows Errors helper copy on failure without leaking raw text', (
    tester,
  ) async {
    final h = await buildHarness();

    await tester.pumpWidget(
      wrap(VaultAutofillQuickTypeSetting(controller: h.quickType)),
    );
    await tester.pumpAndSettle();

    h.setFailReplace(true);
    await tester.tap(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_error')),
      findsOneWidget,
    );
    expect(
      find.text(Errors.vaultAutofillQuickTypeUpdateFailed),
      findsOneWidget,
    );
    expect(find.textContaining('raw_internal_error_42'), findsNothing);

    // Now succeed enabling, then fail disabling.
    h.setFailReplace(false);
    await tester.tap(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_error')),
      findsNothing,
    );

    h.setFailRemove(true);
    await tester.tap(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
    );
    await tester.pumpAndSettle();
    expect(find.text(Errors.vaultAutofillQuickTypeClearFailed), findsOneWidget);
    expect(find.textContaining('raw_clear_error_99'), findsNothing);
  });

  testWidgets('renders inside SettingsAppsTab when provided', (tester) async {
    final h = await buildHarness();

    await tester.pumpWidget(
      wrap(
        SettingsAppsTab(
          vaultAutofill: VaultAutofillQuickTypeSetting(controller: h.quickType),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Password autofill'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings_vault_autofill_quicktype_toggle')),
      findsOneWidget,
    );
  });
}
