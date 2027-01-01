import 'dart:typed_data';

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
import '../support/fake_vault_integrity_pin_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

const _password = 'correct horse battery staple';

void main() {
  late AccountCrypto crypto;
  late FakeVault server;
  late FakeVaultIntegrityPinStore pinStore;
  final accountKey = vaultBiometricAccountKey(
    host: 'https://quark.local',
    username: 'ada',
  )!;

  setUpAll(() async => crypto = await AccountCrypto.load());

  setUp(() {
    server = FakeVault()..loginAuthKey = fakeLoginAuthKey(crypto, _password);
    pinStore = FakeVaultIntegrityPinStore();
  });

  Future<VaultController> pumpPage(
    WidgetTester tester, {
    DateTime? clock,
  }) async {
    final vault = server.controller(
      crypto,
      integrityPinStore: pinStore,
      accountKey: () => accountKey,
      now: clock == null ? null : () => clock,
    );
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

  testWidgets(
    'shows rollback banner with plain words, keeps entries viewable, pauses writes, and resumes after confirmation',
    (tester) async {
      setViewport(tester, const Size(1280, 800));
      final backupTime = DateTime.utc(2026, 12, 15, 10, 0);
      final vault = await pumpPage(tester, clock: backupTime);

      await vault.setUp(_password);
      await vault.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'Bank of Somewhere',
          url: 'https://bank.example/login',
          username: 'ada@example.com',
          password: 'bank-password',
        ),
      );
      final backupManifest = Uint8List.fromList(server.manifest!);
      final backupItems = Map<int, VaultCiphertext>.of(server.items);

      await vault.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'New Site',
          url: 'https://new.example',
          username: 'ada',
          password: 'new-password',
        ),
      );

      // Roll back server to backup snapshot.
      server.items
        ..clear()
        ..addAll(backupItems);
      server.manifest = backupManifest;
      server.manifestCounter = 1;

      await vault.load();
      await tester.pumpAndSettle();

      // Banner shows plain-words prompt and authenticated backup date, with zero jargon.
      expect(
        find.byKey(const ValueKey('vault_integrity_banner')),
        findsOneWidget,
      );
      expect(find.text(Errors.vaultIntegrityRollbackHeadline), findsOneWidget);
      expect(
        find.textContaining(
          'Your vault looks older than it was. Only continue if you restored it yourself.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('2026-12-15'), findsOneWidget);

      // Entries remain visible (no silent lockout).
      expect(find.text('Bank of Somewhere'), findsOneWidget);

      // Confirming "Keep this version" opens a confirmation dialog first.
      await tester.tap(
        find.byKey(const ValueKey('vault_integrity_banner_primary')),
      );
      await tester.pumpAndSettle();
      expect(find.text(Errors.vaultIntegrityKeepVersionTitle), findsOneWidget);

      // Canceling leaves the warning and pin untouched.
      await tester.tap(
        find.byKey(const ValueKey('vault_integrity_confirm_cancel')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vault_integrity_banner')),
        findsOneWidget,
      );
      expect(pinStore.pins[accountKey]?.counter, 2);

      // Confirming adopts the restored version and clears the warning.
      await tester.tap(
        find.byKey(const ValueKey('vault_integrity_banner_primary')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vault_integrity_confirm_confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vault_integrity_banner')),
        findsNothing,
      );
      expect(pinStore.pins[accountKey]?.counter, 1);
      expect(tester.takeException(), isNull);
      vault.lock();
    },
  );

  testWidgets(
    'shows calm notice for unopenable items while keeping readable entries visible',
    (tester) async {
      setViewport(tester, const Size(360, 640));
      final vault = await pumpPage(tester);
      await vault.setUp(_password);
      await vault.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'Readable Login',
          url: 'https://readable.example',
          username: 'ada',
          password: 'pw',
        ),
      );

      server.items[99999] = VaultCiphertext(
        id: 99999,
        ciphertext: Uint8List.fromList(List.filled(48, 3)),
        nonce: Uint8List.fromList(List.filled(24, 3)),
        formatVersion: 2,
      );
      server.manifest = null;
      server.manifestCounter = 0;
      pinStore.pins.clear();

      await vault.load();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vault_unopenable_notice')),
        findsOneWidget,
      );
      expect(find.text(Errors.vaultUnopenableItems(1)), findsOneWidget);
      expect(find.text('Readable Login'), findsOneWidget);
      expect(tester.takeException(), isNull);
      vault.lock();
    },
  );

  testWidgets(
    'shows corrupt-pin and storage-error banners without locking out readable entries',
    (tester) async {
      setViewport(tester, const Size(1280, 800));
      final vault = await pumpPage(tester);
      await vault.setUp(_password);
      await vault.save(
        const VaultItemData(
          kind: VaultItemKind.entry,
          name: 'Home Router',
          url: 'https://router.local',
          username: 'admin',
          password: 'router-password',
        ),
      );

      // Corrupt head pin -> shows destructive banner with Keep this version + Refresh.
      pinStore.corruptAccounts.add(accountKey);
      await vault.load();
      await tester.pumpAndSettle();

      expect(
        find.text(Errors.vaultIntegrityPinCorruptHeadline),
        findsOneWidget,
      );
      expect(find.text('Home Router'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('vault_integrity_banner_primary')),
        findsOneWidget,
      );

      // Unreadable head-pin storage -> shows storage banner with Refresh only (no overwrite action).
      pinStore.corruptAccounts.clear();
      pinStore.failReads = true;
      await vault.load();
      await tester.pumpAndSettle();

      expect(
        find.text(Errors.vaultIntegrityPinStorageHeadline),
        findsOneWidget,
      );
      expect(find.text('Home Router'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('vault_integrity_banner_primary')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('vault_integrity_banner_secondary')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      vault.lock();
    },
  );
}
