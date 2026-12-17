import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Custom domain card (#1558): validation, CNAME record instructions, live
/// verification badges, callbacks, and narrow/wide/large-text layout.
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget card, {
    Size size = wideViewport,
  }) => pumpAt(tester, SingleChildScrollView(child: card), size: size);

  group('CustomDomainVerificationStatus.validateSubdomain', () {
    test(
      'accepts valid subdomains and rejects apex, IPs, and reserved names',
      () {
        expect(
          CustomDomainVerificationStatus.isValidSubdomain('home.mydomain.com'),
          isTrue,
        );
        expect(
          CustomDomainVerificationStatus.isValidSubdomain('HOME.Example.COM.'),
          isTrue,
        );
        expect(
          CustomDomainVerificationStatus.normalize('  HOME.Example.COM.  '),
          'home.example.com',
        );
        for (final invalid in [
          '',
          'quark',
          'mydomain.com',
          'localhost',
          'home.localhost',
          'quark.local',
          'quark-1234.tailnet.ts.net',
          '100.64.0.1',
          'https://home.mydomain.com',
          'home.mydomain.com:8080',
          'home.mydomain.com/files',
          '-home.mydomain.com',
          'home..mydomain.com',
          'home.mydomain.123',
        ]) {
          expect(
            CustomDomainVerificationStatus.isValidSubdomain(invalid),
            isFalse,
            reason: '$invalid should be rejected',
          );
        }
      },
    );
  });

  testWidgets('shows loader while loading', (tester) async {
    await pump(
      tester,
      const QuarkCustomDomainCard(
        status: CustomDomainVerificationStatus.unconfigured,
        isLoading: true,
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('custom_domain_input')), findsNothing);
  });

  testWidgets('shows initial error with Retry button', (tester) async {
    var retries = 0;
    await pump(
      tester,
      QuarkCustomDomainCard(
        status: CustomDomainVerificationStatus.unconfigured,
        error: "Couldn't load custom domain settings.",
        onRetry: () => retries++,
      ),
    );
    expect(find.text("Couldn't load custom domain settings."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('custom_domain_retry')));
    expect(retries, 1);
  });

  testWidgets('validates inline and saves normalized subdomain', (
    tester,
  ) async {
    final saved = <String>[];
    await pump(
      tester,
      QuarkCustomDomainCard(
        status: CustomDomainVerificationStatus.unconfigured,
        onSave: saved.add,
      ),
    );

    // Save is disabled while empty.
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('custom_domain_save')),
          )
          .onPressed,
      isNull,
    );

    // Apex domain shows inline error and keeps Save disabled.
    await tester.enterText(
      find.byKey(const ValueKey('custom_domain_input')),
      'mydomain.com',
    );
    await tester.pump();
    expect(
      find.textContaining('root domains cannot use CNAME'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('custom_domain_save')),
          )
          .onPressed,
      isNull,
    );

    // Valid subdomain enables Save and passes normalized value.
    await tester.enterText(
      find.byKey(const ValueKey('custom_domain_input')),
      'Home.MyDomain.COM.',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('custom_domain_save')));
    expect(saved, ['home.mydomain.com']);
  });

  testBothViewports(
    'shows CNAME instructions, copy buttons, Check DNS, Clear, and badge',
    (tester, size) async {
      final copied = <String>[];
      var checks = 0;
      var clears = 0;
      await pump(
        tester,
        QuarkCustomDomainCard(
          status: CustomDomainVerificationStatus.notPropagated,
          domain: 'home.mydomain.com',
          cnameTarget: 'quark-abcd1234.tailnet.ts.net',
          onSave: (_) {},
          onClear: () => clears++,
          onCheckDns: () => checks++,
          onCopy: (text) async => copied.add(text),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('custom_domain_badge_notPropagated')),
        findsOneWidget,
      );
      expect(find.text('DNS not propagated yet'), findsOneWidget);
      expect(find.text('CNAME'), findsOneWidget);
      expect(find.text('home.mydomain.com'), findsWidgets);
      expect(find.text('quark-abcd1234.tailnet.ts.net'), findsOneWidget);
      expect(find.textContaining('Private remote access only'), findsOneWidget);
      expect(find.textContaining('Tailscale'), findsNothing);
      expect(find.textContaining('Tailnet-only'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('custom_domain_copy_name')));
      await tester.tap(find.byKey(const ValueKey('custom_domain_copy_target')));
      await tester.tap(find.byKey(const ValueKey('custom_domain_check_dns')));
      await tester.tap(find.byKey(const ValueKey('custom_domain_clear')));
      expect(copied, ['home.mydomain.com', 'quark-abcd1234.tailnet.ts.net']);
      expect(checks, 1);
      expect(clears, 1);
    },
  );

  testWidgets('renders Verified and Mismatch badges and details', (
    tester,
  ) async {
    await pump(
      tester,
      QuarkCustomDomainCard(
        status: CustomDomainVerificationStatus.verified,
        domain: 'home.mydomain.com',
        cnameTarget: 'quark-abcd1234.tailnet.ts.net',
        resolvedTarget: 'quark-abcd1234.tailnet.ts.net',
        onSave: (_) {},
        onClear: () {},
        onCheckDns: () {},
      ),
    );
    expect(
      find.byKey(const ValueKey('custom_domain_badge_verified')),
      findsOneWidget,
    );
    expect(find.text('Verified'), findsOneWidget);

    await pump(
      tester,
      QuarkCustomDomainCard(
        status: CustomDomainVerificationStatus.mismatch,
        domain: 'home.mydomain.com',
        cnameTarget: 'quark-abcd1234.tailnet.ts.net',
        resolvedTarget: 'other.example.net',
        onSave: (_) {},
        onClear: () {},
        onCheckDns: () {},
      ),
    );
    expect(
      find.byKey(const ValueKey('custom_domain_badge_mismatch')),
      findsOneWidget,
    );
    expect(find.text('Mismatch'), findsOneWidget);
    expect(find.textContaining('other.example.net'), findsOneWidget);
  });

  testLargeText('survives large text when configured', (tester, size) async {
    await pump(
      tester,
      QuarkCustomDomainCard(
        status: CustomDomainVerificationStatus.notPropagated,
        domain: 'home.mydomain.com',
        cnameTarget: 'quark-abcd1234.tailnet.ts.net',
        onSave: (_) {},
        onClear: () {},
        onCheckDns: () {},
        onCopy: (_) async {},
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
