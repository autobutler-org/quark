import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/vault_item.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/widgets/vault/vault_autofill_linked_apps.dart';
import 'package:quark/widgets/vault/vault_entry_page.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_vault.dart';

const _password = 'correct horse battery staple';
const _bankDigest =
    '14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:'
    '16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5';

void main() {
  Widget wrap(Widget child) => MaterialApp(
    theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  group('VaultAutofillLinkedApps', () {
    testWidgets('renders nothing when no Android apps are linked', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(VaultAutofillLinkedApps(apps: const [], onUnlink: (_) {})),
      );

      expect(
        find.byKey(const ValueKey('vault_linked_apps_section')),
        findsNothing,
      );
      expect(find.text('Linked Android apps'), findsNothing);
    });

    testWidgets(
      'shows human-readable app labels, never raw digests, and fires onUnlink',
      (tester) async {
        final unlinked = <VaultAndroidApp>[];
        const apps = [
          VaultAndroidApp(
            packageName: 'com.example.bank',
            sha256CertFingerprints: [_bankDigest],
            label: 'Example Bank',
          ),
          VaultAndroidApp(
            packageName: 'org.example.mail',
            sha256CertFingerprints: [_bankDigest],
          ),
        ];

        await tester.pumpWidget(
          wrap(VaultAutofillLinkedApps(apps: apps, onUnlink: unlinked.add)),
        );

        expect(
          find.byKey(const ValueKey('vault_linked_apps_section')),
          findsOneWidget,
        );
        expect(find.text('Linked Android apps'), findsOneWidget);
        expect(find.text('Example Bank'), findsOneWidget);
        expect(find.text('com.example.bank'), findsOneWidget);
        expect(find.text('org.example.mail'), findsOneWidget);
        // Never display raw signing certificate digests to the user.
        expect(find.textContaining('14:6D:E9'), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('vault_unlink_app_com.example.bank')),
        );
        await tester.pump();

        expect(unlinked, [apps.first]);
      },
    );

    testWidgets('disables Unlink buttons while unlinking is in progress', (
      tester,
    ) async {
      var calls = 0;
      await tester.pumpWidget(
        wrap(
          VaultAutofillLinkedApps(
            apps: const [
              VaultAndroidApp(
                packageName: 'com.example.bank',
                sha256CertFingerprints: [_bankDigest],
                label: 'Example Bank',
              ),
            ],
            isUnlinking: true,
            onUnlink: (_) => calls++,
          ),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('vault_unlink_app_com.example.bank')),
      );
      await tester.pump();
      expect(calls, 0);
    });
  });

  group('VaultEntryPage unlinking (#3601)', () {
    late AccountCrypto crypto;

    setUpAll(() async => crypto = await AccountCrypto.load());

    testWidgets(
      'confirms and unlinks a linked Android app from the entry details page',
      (tester) async {
        final server = FakeVault()
          ..loginAuthKey = fakeLoginAuthKey(crypto, _password);
        final vault = server.controller(crypto);
        addTearDown(vault.dispose);

        await vault.load();
        await vault.setUp(_password);
        final id = await vault.save(
          const VaultItemData(
            kind: VaultItemKind.entry,
            name: 'Example Bank',
            url: 'https://bank.example',
            username: 'grace',
            password: 'secret-password',
            androidApps: [
              VaultAndroidApp(
                packageName: 'com.example.bank',
                sha256CertFingerprints: [_bankDigest],
                label: 'Example Bank',
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
            home: VaultEntryPage(controller: vault, entryId: id),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Linked Android apps'), findsOneWidget);
        expect(find.text('com.example.bank'), findsOneWidget);

        // Tap Unlink, then cancel first: link stays intact.
        await tester.tap(
          find.byKey(const ValueKey('vault_unlink_app_com.example.bank')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Unlink Example Bank?'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('unlink_vault_app_cancel')));
        await tester.pumpAndSettle();
        expect(vault.itemById(id)!.data.androidApps, hasLength(1));

        // Tap Unlink again and confirm: link is removed and saved.
        await tester.tap(
          find.byKey(const ValueKey('vault_unlink_app_com.example.bank')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('unlink_vault_app_confirm')),
        );
        await tester.pumpAndSettle();

        expect(vault.itemById(id)!.data.androidApps, isEmpty);
        expect(
          find.byKey(const ValueKey('vault_linked_apps_section')),
          findsNothing,
        );
        expect(find.text('Unlinked from Example Bank'), findsOneWidget);
        vault.lock();
      },
    );
  });
}
