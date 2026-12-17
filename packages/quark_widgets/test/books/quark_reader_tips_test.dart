import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// #4916: the first-time reading tips overlay divides the page into its tap
/// areas across all three tap layouts, fits narrow phones without clipping,
/// dismisses on one tap, honors reduced motion, and announces once without
/// showing visually when a screen reader is active.
void main() {
  final overlay = find.byKey(const ValueKey('reader_tips_overlay'));
  final leftArea = find.byKey(const ValueKey('reader_tips_area_left'));
  final centerArea = find.byKey(const ValueKey('reader_tips_area_center'));
  final rightArea = find.byKey(const ValueKey('reader_tips_area_right'));
  final appearance = find.byKey(const ValueKey('reader_tips_appearance'));
  final dismissHint = find.byKey(const ValueKey('reader_tips_dismiss_hint'));

  testBothViewports('fits all labels inside their columns without clipping', (
    tester,
    size,
  ) async {
    await pumpAt(tester, QuarkReaderTips(onDismiss: () {}), size: size);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(overlay, findsOneWidget);
    expect(appearance, findsOneWidget);
    expect(dismissHint, findsOneWidget);

    final leftRect = tester.getRect(leftArea);
    final centerRect = tester.getRect(centerArea);
    final rightRect = tester.getRect(rightArea);
    expect(leftRect.left, greaterThanOrEqualTo(0));
    expect(leftRect.right, lessThanOrEqualTo(centerRect.left));
    expect(centerRect.right, lessThanOrEqualTo(rightRect.left));
    expect(rightRect.right, lessThanOrEqualTo(size.width));

    for (final (areaFinder, label) in [
      (leftArea, QuarkReaderTips.defaultBackLabel),
      (centerArea, QuarkReaderTips.defaultMenuLabel),
      (rightArea, QuarkReaderTips.defaultForwardLabel),
    ]) {
      final textFinder = find.descendant(
        of: areaFinder,
        matching: find.text(label),
      );
      expect(textFinder, findsOneWidget);
      final areaRect = tester.getRect(areaFinder);
      final textRect = tester.getRect(textFinder);
      expect(textRect.left, greaterThanOrEqualTo(areaRect.left));
      expect(textRect.right, lessThanOrEqualTo(areaRect.right));
      expect(textRect.top, greaterThanOrEqualTo(areaRect.top));
      expect(textRect.bottom, lessThanOrEqualTo(areaRect.bottom));
    }

    final appearanceRect = tester.getRect(appearance);
    expect(appearanceRect.left, greaterThanOrEqualTo(0));
    expect(appearanceRect.right, lessThanOrEqualTo(size.width));
    expect(
      find.text(QuarkReaderTips.defaultAppearanceCalloutLabel),
      findsOneWidget,
    );
  });

  for (final (layout, expectedLeft, expectedCenter, expectedRight) in [
    (
      ReaderTapLayout.standard,
      QuarkReaderTips.defaultBackLabel,
      QuarkReaderTips.defaultMenuLabel,
      QuarkReaderTips.defaultForwardLabel,
    ),
    (
      ReaderTapLayout.leftHanded,
      QuarkReaderTips.defaultForwardLabel,
      QuarkReaderTips.defaultMenuLabel,
      QuarkReaderTips.defaultBackLabel,
    ),
    (
      ReaderTapLayout.forwardAnywhere,
      QuarkReaderTips.defaultForwardLabel,
      QuarkReaderTips.defaultMenuLabel,
      QuarkReaderTips.defaultForwardLabel,
    ),
  ]) {
    testBothViewports('draws ${layout.name} tap layout accurately', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        QuarkReaderTips(tapLayout: layout, onDismiss: () {}),
        size: size,
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.descendant(of: leftArea, matching: find.text(expectedLeft)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: centerArea, matching: find.text(expectedCenter)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: rightArea, matching: find.text(expectedRight)),
        findsOneWidget,
      );
    });
  }

  testBothViewports('renders custom areas without the Aa callout', (
    tester,
    size,
  ) async {
    const customAreas = [
      ReaderTipArea(
        id: 'scroll',
        regionLabel: 'Page',
        label: 'Scroll to turn pages, or pinch to zoom',
        icon: QuarkIcons.arrow_downward_rounded,
        flex: 2,
      ),
      ReaderTipArea(
        id: 'jump',
        regionLabel: 'Right edge',
        label: 'Drag here to jump to a page',
        icon: QuarkIcons.arrow_upward_rounded,
      ),
    ];
    await pumpAt(
      tester,
      QuarkReaderTips(
        areas: customAreas,
        showAppearanceCallout: false,
        onDismiss: () {},
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(appearance, findsNothing);
    expect(
      find.byKey(const ValueKey('reader_tips_area_scroll')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('reader_tips_area_jump')), findsOneWidget);
    expect(find.text('Scroll to turn pages, or pinch to zoom'), findsOneWidget);
    expect(find.text('Drag here to jump to a page'), findsOneWidget);
  });

  testWidgets('tapping anywhere on the overlay calls onDismiss', (
    tester,
  ) async {
    var dismissals = 0;
    await pumpAt(tester, QuarkReaderTips(onDismiss: () => dismissals++));
    await tester.pumpAndSettle();

    await tester.tap(leftArea);
    await tester.pump();
    await tester.tap(centerArea);
    await tester.pump();
    await tester.tap(rightArea);
    await tester.pump();
    await tester.tap(appearance);
    await tester.pump();

    expect(dismissals, 4);
  });

  testWidgets('draws nothing when visible is false', (tester) async {
    await pumpAt(tester, QuarkReaderTips(visible: false, onDismiss: () {}));
    await tester.pumpAndSettle();

    expect(overlay, findsNothing);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from the tokens', (tester) async {
      await pumpAt(
        tester,
        QuarkReaderTips(onDismiss: () {}),
        brightness: brightness,
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final backdrop = tester.widget<DecoratedBox>(
        find.descendant(of: overlay, matching: find.byType(DecoratedBox)).first,
      );
      expect(
        (backdrop.decoration as BoxDecoration).color,
        tokens.background.withValues(alpha: 0.92),
      );
      final labelWidget = tester.widget<Text>(
        find.text(QuarkReaderTips.defaultMenuLabel),
      );
      expect(labelWidget.style?.color, tokens.foreground);
    });
  }

  final tipsFade = find.descendant(
    of: find.byType(QuarkReaderTips),
    matching: find.byType(FadeTransition),
  );

  testWidgets('animates in under normal motion', (tester) async {
    await pumpAt(tester, QuarkReaderTips(onDismiss: () {}));

    final fade = tester.widget<FadeTransition>(tipsFade);
    expect(fade.opacity.value, lessThan(1));

    await tester.pump(QuarkReaderTips.fadeDuration);
    expect(fade.opacity.value, 1);
  });

  testWidgets('appears and dismisses without motion when animations disabled', (
    tester,
  ) async {
    Widget buildTree(bool visible) => MaterialApp(
      theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
      home: MediaQuery(
        data: const MediaQueryData(size: wideViewport, disableAnimations: true),
        child: Scaffold(
          body: QuarkReaderTips(visible: visible, onDismiss: () {}),
        ),
      ),
    );

    await tester.pumpWidget(buildTree(true));
    expect(overlay, findsOneWidget);
    expect(tipsFade, findsNothing);

    await tester.pumpWidget(buildTree(false));
    expect(overlay, findsNothing);
  });

  testWidgets('honors platform reduceMotion without motion', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await pumpAt(tester, QuarkReaderTips(onDismiss: () {}));
    expect(overlay, findsOneWidget);
    expect(tipsFade, findsNothing);
  });

  testWidgets(
    'suppresses visual overlay and announces once for screen reader',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      var dismissals = 0;
      await pumpAt(
        tester,
        QuarkReaderTips(
          tapLayout: ReaderTapLayout.leftHanded,
          onDismiss: () => dismissals++,
        ),
      );
      await tester.pump();

      expect(overlay, findsNothing);
      expect(dismissals, 1);
      final announcements = tester.takeAnnouncements();
      expect(announcements, hasLength(1));
      expect(
        announcements.single.message,
        QuarkReaderTips.announcementFor(tapLayout: ReaderTapLayout.leftHanded),
      );
      expect(
        announcements.single.message,
        contains('Left side: Tap here to go forward.'),
      );
      expect(
        announcements.single.message,
        contains('Right side: Tap here to go back.'),
      );
      expect(
        announcements.single.message,
        contains('Change the text size and colors here.'),
      );
      expect(announcements.single.textDirection, TextDirection.ltr);
    },
  );

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, QuarkReaderTips(onDismiss: () {}), size: size);
    await tester.pumpAndSettle();
    await expectTapTargetGuidelines(tester);
  });
}
