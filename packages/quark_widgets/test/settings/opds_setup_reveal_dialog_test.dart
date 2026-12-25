// cspell:ignore opds OPDS KOReader Kobo Symfonium
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const sampleCredential = OpdsCreatedCredential(
    label: 'Kindle Paperwhite',
    password: 'K7M9-P2XQ-4VN8-R3WT-6BHY',
    username: 'alice',
    addresses: [
      OpdsAddressItem(
        kind: 'local',
        label: 'Home Wi-Fi',
        url: 'https://quark.local/opds',
      ),
      OpdsAddressItem(
        kind: 'remote',
        label: 'Remote access',
        url: 'https://quark.tailnet.ts.net/opds',
      ),
    ],
    guides: [
      OpdsGuideItem(
        client: 'KOReader',
        steps: 'Open Search -> OPDS catalog -> + and enter Quark.',
      ),
      OpdsGuideItem(
        client: 'Moon+ Reader',
        steps: 'Open Net Library and tap Add new catalog.',
      ),
      OpdsGuideItem(
        client: 'Kobo',
        steps: 'Install KOReader on your Kobo to browse OPDS catalogs.',
      ),
    ],
    tlsNote: 'KOReader and Moon+ Reader work with home certificates.',
  );

  testBothViewports(
    'OpdsSetupRevealDialog renders cleanly and meets tap target guidelines',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: OpdsSetupRevealDialog(
              credential: sampleCredential,
              onCopyAddress: (_) async {},
              onCopyUsername: (_) async {},
              onCopyPassword: (_) async {},
              onDone: () {},
            ),
          ),
        ),
        size: size,
      );

      expect(find.text('Reading app ready'), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_address')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_username')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_password')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_tls_note')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_qr')), findsNothing);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets(
    'OpdsSetupRevealDialog switches addresses, guides, toggles URL-only QR, '
    'and fires copy/done callbacks',
    (tester) async {
      String? copiedAddress;
      String? copiedUsername;
      String? copiedPassword;
      var done = false;

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: OpdsSetupRevealDialog(
            credential: sampleCredential,
            onCopyAddress: (v) async => copiedAddress = v,
            onCopyUsername: (v) async => copiedUsername = v,
            onCopyPassword: (v) async => copiedPassword = v,
            onDone: () => done = true,
          ),
        ),
      );

      // Switch to Remote access address.
      await tester.tap(
        find.byKey(const ValueKey('opds_setup_address_choice_remote_1')),
      );
      await tester.pump();
      expect(find.text('https://quark.tailnet.ts.net/opds'), findsOneWidget);

      // Toggle QR code: must encode ONLY the selected URL, never the password.
      await tester.tap(find.byKey(const ValueKey('opds_setup_qr_toggle')));
      await tester.pump();
      final qr = tester.widget<QuarkQrCode>(
        find.byKey(const ValueKey('opds_setup_qr')),
      );
      expect(qr.data, 'https://quark.tailnet.ts.net/opds');
      expect(qr.data.contains(sampleCredential.password!), isFalse);

      // Switch setup guide to Kobo.
      final koboTab = find.byKey(const ValueKey('opds_setup_guide_tab_2'));
      await tester.ensureVisible(koboTab);
      await tester.tap(koboTab);
      await tester.pump();
      expect(find.textContaining('Install KOReader'), findsOneWidget);

      // Copy buttons fire with exact values.
      for (final copyKey in const [
        'opds_setup_copy_address',
        'opds_setup_copy_username',
        'opds_setup_copy_password',
      ]) {
        final btn = find.descendant(
          of: find.byKey(ValueKey(copyKey)),
          matching: find.byType(CopyButton),
        );
        await tester.ensureVisible(btn);
        await tester.tap(btn);
      }
      await tester.pump();

      expect(copiedAddress, 'https://quark.tailnet.ts.net/opds');
      expect(copiedUsername, 'alice');
      expect(copiedPassword, 'K7M9-P2XQ-4VN8-R3WT-6BHY');

      final doneBtn = find.byKey(const ValueKey('opds_setup_reveal_done'));
      await tester.ensureVisible(doneBtn);
      await tester.tap(doneBtn);
      await tester.pump();
      expect(done, isTrue);
    },
  );

  testWidgets('OpdsSetupRevealDialog hides password box in guide-only mode', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: OpdsSetupRevealDialog(
          credential: const OpdsCreatedCredential(
            label: '',
            username: 'alice',
            addresses: [
              OpdsAddressItem(
                kind: 'local',
                label: 'Home Wi-Fi',
                url: 'https://quark.local/opds',
              ),
            ],
            guides: [OpdsGuideItem(client: 'KOReader', steps: 'Steps here.')],
            tlsNote: '',
          ),
          onDone: () {},
        ),
      ),
    );

    expect(find.text('Reading app setup'), findsOneWidget);
    expect(find.byKey(const ValueKey('opds_setup_password')), findsNothing);
    expect(find.byKey(const ValueKey('opds_setup_tls_note')), findsNothing);
  });

  testBothViewports(
    'OpdsSetupRevealDialog with music copy uses music words and keys',
    (tester, size) async {
      String? copiedPassword;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: OpdsSetupRevealDialog(
              copy: DeviceAppCopy.musicApps,
              credential: const OpdsCreatedCredential(
                label: 'My phone',
                password: 'K7M9-P2XQ-4VN8-R3WT-6BHY',
                username: 'alice',
                addresses: [
                  OpdsAddressItem(
                    kind: 'local',
                    label: 'Home Wi-Fi',
                    url: 'https://quark.local',
                  ),
                ],
                guides: [
                  OpdsGuideItem(
                    client: 'Symfonium (Android)',
                    steps: 'Add a Subsonic media provider.',
                  ),
                ],
                tlsNote: 'Android apps can trust the home certificate.',
              ),
              onCopyPassword: (text) async => copiedPassword = text,
              onDone: () {},
            ),
          ),
        ),
        size: size,
      );

      expect(find.text('Music app ready'), findsOneWidget);
      expect(find.text('Server address'), findsOneWidget);
      expect(find.text('Music app password'), findsOneWidget);
      expect(find.text('Catalog address'), findsNothing);
      expect(find.textContaining('only opens your music'), findsOneWidget);
      expect(find.byKey(const ValueKey('music_apps_address')), findsOneWidget);
      expect(find.byKey(const ValueKey('opds_setup_address')), findsNothing);
      expect(find.text('https://quark.local'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music_apps_guide_steps')),
        findsOneWidget,
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('music_apps_copy_password')),
      );
      await tester.tap(find.byKey(const ValueKey('music_apps_copy_password')));
      await tester.pump();
      expect(copiedPassword, 'K7M9-P2XQ-4VN8-R3WT-6BHY');
      expect(tester.takeException(), isNull);
    },
  );
}
