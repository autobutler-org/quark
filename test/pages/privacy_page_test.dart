// cspell:words libtailscale
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/privacy_page.dart';
import 'package:quark/widgets/privacy/privacy_summary_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/text_scale.dart';

void main() {
  Future<void> pumpPrivacy(
    WidgetTester tester, {
    String? initialSection,
    ThemeData? theme,
    Size size = const Size(390, 844),
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: PrivacyPage(initialSection: initialSection),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders summary and all four disclosure sections', (
    tester,
  ) async {
    await pumpPrivacy(tester, size: const Size(1280, 900));

    expect(find.byKey(const ValueKey('privacy_summary')), findsOneWidget);
    for (final point in kPrivacySummaryPoints) {
      expect(find.text(point.headline), findsOneWidget);
    }

    expect(
      find.byKey(const ValueKey('privacy_section_overview')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('privacy_section_permissions')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('privacy_section_security')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('privacy_section_external')),
      findsOneWidget,
    );
    expect(find.text('Photo Library & Media Location'), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Microphone / Audio Recording'), findsOneWidget);
    // The same three uses as docs/privacy-policy.md (#5939).
    expect(find.textContaining('voice room is not recorded'), findsOneWidget);
    expect(find.text('Local Network Discovery'), findsOneWidget);
    expect(find.text('Location When In Use'), findsOneWidget);
    expect(find.text('Notifications & Exact Alarms'), findsOneWidget);
    expect(find.text('Background Sync & Media Playback'), findsOneWidget);
    expect(find.text('Biometrics'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('initialSection jumps directly to permissions section', (
    tester,
  ) async {
    await pumpPrivacy(
      tester,
      initialSection: 'permissions',
      size: const Size(390, 640),
    );

    final scrollPosition = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('privacy_scroll')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    expect(scrollPosition.pixels, greaterThan(0));

    final chip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('privacy_jump_permissions')),
    );
    expect(chip.selected, isTrue);

    final sectionTop = tester
        .getTopLeft(find.byKey(const ValueKey('privacy_section_permissions')))
        .dy;
    expect(sectionTop, lessThan(640));
    expect(tester.takeException(), isNull);
  });

  testWidgets('initialSection jumps directly to security section', (
    tester,
  ) async {
    await pumpPrivacy(
      tester,
      initialSection: 'security',
      size: const Size(390, 640),
    );

    final scrollPosition = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('privacy_scroll')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    expect(scrollPosition.pixels, greaterThan(0));

    final chip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('privacy_jump_security')),
    );
    expect(chip.selected, isTrue);

    final sectionTop = tester
        .getTopLeft(find.byKey(const ValueKey('privacy_section_security')))
        .dy;
    expect(sectionTop, lessThan(640));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a jump chip scrolls to the target section', (
    tester,
  ) async {
    await pumpPrivacy(tester, size: const Size(390, 640));

    final externalChip = find.byKey(const ValueKey('privacy_jump_external'));
    await tester.ensureVisible(externalChip);
    await tester.tap(externalChip);
    await tester.pumpAndSettle();

    final chip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('privacy_jump_external')),
    );
    expect(chip.selected, isTrue);

    final scrollPosition = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('privacy_scroll')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    expect(scrollPosition.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a jump chip does not scroll in steps under iOS Reduce Motion', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpPrivacy(tester, size: const Size(390, 640));
    final position = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('privacy_scroll')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;

    await tester.tap(find.byKey(const ValueKey('privacy_jump_permissions')));
    await tester.pump();
    final jumped = position.pixels;
    await tester.pumpAndSettle();

    expect(jumped, greaterThan(0));
    expect(position.pixels, jumped);
  });

  testWidgets('renders cleanly in light mode and under reduced motion', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await pumpPrivacy(
      tester,
      initialSection: 'security',
      theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
      size: const Size(390, 844),
    );

    await tester.tap(find.byKey(const ValueKey('privacy_jump_permissions')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('agrees with docs/privacy-policy.md and names no vendor', (
    tester,
  ) async {
    await pumpPrivacy(tester);

    final page = _pageCopy(tester);
    final document = File('docs/privacy-policy.md').readAsStringSync();
    final updated = RegExp(r'Last updated: \w+ \d+, \d{4}');
    expect(updated.stringMatch(page), isNotNull);
    expect(updated.stringMatch(page), updated.stringMatch(document));

    for (final copy in [page, document]) {
      final lower = copy.toLowerCase();
      for (final vendor in [
        'tailscale',
        'headscale',
        'tsnet',
        'wireguard',
        'libtailscale',
        'tailnet',
      ]) {
        expect(lower, isNot(contains(vendor)));
      }
    }
  });

  test('the policy names every permission the Android app declares', () {
    final document = File('docs/privacy-policy.md').readAsStringSync();
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    final permissions = RegExp(
      r'<uses-permission android:name="android\.permission\.(\w+)"',
    ).allMatches(manifest).map((match) => match.group(1)!);

    expect(permissions, isNotEmpty);
    expect(permissions.where((name) => !document.contains('`$name`')), isEmpty);
  });

  testLargeText('PrivacyPage lays out and keeps accessible tap targets', (
    tester,
    _,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: const PrivacyPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });
}

String _pageCopy(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
    .join('\n');
