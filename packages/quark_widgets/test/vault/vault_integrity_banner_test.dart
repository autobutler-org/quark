import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'lays out rollback warning cleanly at narrow and wide viewports',
    (tester, size) async {
      await pumpAt(
        tester,
        VaultIntegrityBanner(
          headline: 'Your vault looks older than it was',
          message:
              'Your vault looks older than it was. Only continue if you '
              'restored it yourself. The entries shown here are from 2026-12-15.',
          severity: VaultIntegrityBannerSeverity.warning,
          primaryActionLabel: 'Keep this version',
          onPrimaryAction: () {},
          secondaryActionLabel: 'Refresh',
          onSecondaryAction: () {},
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('vault_integrity_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('vault_integrity_banner_headline')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('vault_integrity_banner_message')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('vault_integrity_banner_primary')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('vault_integrity_banner_secondary')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('lays out destructive and info variants without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          VaultIntegrityBanner(
            keyPrefix: 'tampered_banner',
            headline: "Some entries in your vault don't match what was saved",
            message:
                '2 saved entries are missing and 1 looks different from what '
                'was saved.',
            severity: VaultIntegrityBannerSeverity.destructive,
            primaryActionLabel: 'Keep this version',
            onPrimaryAction: () {},
          ),
          const VaultIntegrityBanner(
            keyPrefix: 'unopenable_banner',
            headline: "1 item couldn't be opened",
            message:
                'Your other entries are still available to view, copy, and '
                'export.',
            severity: VaultIntegrityBannerSeverity.info,
          ),
        ],
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('tampered_banner')), findsOneWidget);
    expect(find.byKey(const ValueKey('unopenable_banner')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('unopenable_banner_primary')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('invokes primary and secondary callbacks', (tester) async {
    var primary = 0;
    var secondary = 0;
    await pumpAt(
      tester,
      VaultIntegrityBanner(
        headline: 'Your vault looks older than it was',
        message: 'Only continue if you restored it yourself.',
        primaryActionLabel: 'Keep this version',
        onPrimaryAction: () => primary++,
        secondaryActionLabel: 'Refresh',
        onSecondaryAction: () => secondary++,
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('vault_integrity_banner_primary')),
    );
    await tester.tap(
      find.byKey(const ValueKey('vault_integrity_banner_secondary')),
    );
    await tester.pump();

    expect(primary, 1);
    expect(secondary, 1);
  });

  testWidgets('disables buttons and shows loader while busy', (tester) async {
    var primary = 0;
    var secondary = 0;
    await pumpAt(
      tester,
      VaultIntegrityBanner(
        headline: 'Your vault looks older than it was',
        message: 'Only continue if you restored it yourself.',
        primaryActionLabel: 'Keep this version',
        onPrimaryAction: () => primary++,
        secondaryActionLabel: 'Refresh',
        onSecondaryAction: () => secondary++,
        isBusy: true,
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('vault_integrity_banner_primary')),
    );
    await tester.tap(
      find.byKey(const ValueKey('vault_integrity_banner_secondary')),
    );
    await tester.pump();

    expect(primary, 0);
    expect(secondary, 0);
  });
}
