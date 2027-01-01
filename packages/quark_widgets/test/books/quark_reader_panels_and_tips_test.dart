import 'dart:ui'
    show DisplayFeature, DisplayFeatureState, DisplayFeatureType, Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// The reader's panel beside the page (#4846): under it on a phone, beside
  /// it on a wide screen, never over it, and keyed by its prefix.
  group('QuarkReaderPanel', () {
    late int closed;

    setUp(() => closed = 0);

    Widget panel({bool isOpen = true, double maxHeightFactor = 0.5}) =>
        QuarkReaderPanel(
          isOpen: isOpen,
          page: const SizedBox.expand(key: ValueKey('page')),
          title: 'Contents',
          keyPrefix: 'test',
          maxHeightFactor: maxHeightFactor,
          onClose: () => closed++,
          child: ListView(
            children: [
              for (var i = 0; i < 30; i++)
                SizedBox(height: 56, child: Text('Row $i')),
            ],
          ),
        );

    final page = find.byKey(const ValueKey('page'));
    final sheet = find.byKey(const ValueKey('test_panel'));

    testBothViewports('sits beside the page, never over it', (
      tester,
      size,
    ) async {
      await pumpAt(tester, panel(maxHeightFactor: 0.7), size: size);
      final pageRect = tester.getRect(page);
      final panelRect = tester.getRect(sheet);
      expect(pageRect.overlaps(panelRect), isFalse);
      if (size == narrowViewport) {
        expect(panelRect.top, greaterThanOrEqualTo(pageRect.bottom));
        expect(panelRect.height, lessThanOrEqualTo(size.height * 0.7));
      } else {
        expect(panelRect.left, greaterThanOrEqualTo(pageRect.right));
        expect(panelRect.width, QuarkReaderPanel.sideWidth);
      }
      expect(find.text('Contents'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testLargeText('grows with the text and still leaves some page', (
      tester,
      size,
    ) async {
      await pumpAt(tester, panel(), size: size);
      expect(tester.takeException(), isNull);
      final height = tester.getSize(sheet).height;
      if (size == narrowViewport) {
        expect(height, greaterThan(size.height * 0.5));
      }
      expect(tester.getSize(page).longestSide, greaterThan(0));
      expect(tester.getSize(page).height, greaterThan(0));
    });

    testBothViewports('shows only the page while closed', (tester, size) async {
      await pumpAt(tester, panel(isOpen: false), size: size);
      expect(sheet, findsNothing);
      expect(tester.getSize(page), tester.getSize(find.byType(Scaffold)));
    });

    testWidgets('close calls back', (tester) async {
      await pumpAt(tester, panel(), size: narrowViewport);
      await tester.tap(find.byKey(const ValueKey('test_close')));
      expect(closed, 1);
    });

    testWidgets('aligns page and panel across a vertical hinge (#6047)', (
      tester,
    ) async {
      const size = Size(951, 669);
      const hinge = Rect.fromLTRB(467, 0, 484, 669);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              displayFeatures: const [
                DisplayFeature(
                  bounds: hinge,
                  type: DisplayFeatureType.hinge,
                  state: DisplayFeatureState.postureHalfOpened,
                ),
              ],
            ),
            child: child!,
          ),
          home: Scaffold(body: panel()),
        ),
      );
      await tester.pump();

      final pageRect = tester.getRect(page);
      final panelRect = tester.getRect(sheet);
      expect(pageRect.right, lessThanOrEqualTo(hinge.left));
      expect(panelRect.left, greaterThanOrEqualTo(hinge.right));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'splits page above and panel below a horizontal tabletop fold (#6047)',
      (tester) async {
        const size = Size(669, 951);
        const hinge = Rect.fromLTRB(0, 467, 669, 484);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                displayFeatures: const [
                  DisplayFeature(
                    bounds: hinge,
                    type: DisplayFeatureType.hinge,
                    state: DisplayFeatureState.postureHalfOpened,
                  ),
                ],
              ),
              child: child!,
            ),
            home: Scaffold(body: panel()),
          ),
        );
        await tester.pump();

        final pageRect = tester.getRect(page);
        final panelRect = tester.getRect(sheet);
        expect(pageRect.bottom, lessThanOrEqualTo(hinge.top));
        expect(panelRect.top, greaterThanOrEqualTo(hinge.bottom));
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports('opening and closing keeps the page\'s state', (
      tester,
      size,
    ) async {
      Widget withPage({required bool isOpen}) => QuarkReaderPanel(
        isOpen: isOpen,
        page: const TextField(key: ValueKey('kept')),
        title: 'Contents',
        onClose: () {},
        child: const SizedBox(height: 120),
      );
      await pumpAt(tester, withPage(isOpen: false), size: size);
      await tester.enterText(find.byKey(const ValueKey('kept')), 'page 87');
      await pumpAt(tester, withPage(isOpen: true), size: size);
      expect(find.text('page 87'), findsOneWidget);
      await pumpAt(tester, withPage(isOpen: false), size: size);
      expect(find.text('page 87'), findsOneWidget);
    });
  });

  /// The "Text and page" panel: where it sits beside the page at each width,
  /// that it never covers the whole page, and its close and reset buttons.
  group('QuarkReaderSettingsSheet', () {
    late List<String> events;

    setUp(() => events = []);

    Widget sheet({
      bool isOpen = true,
      int sections = 2,
      VoidCallback? onShowTips,
    }) => QuarkReaderSettingsSheet(
      isOpen: isOpen,
      page: const SizedBox.expand(key: ValueKey('page')),
      sections: [
        for (var i = 0; i < sections; i++)
          SizedBox(height: 120, child: Text('Section $i')),
      ],
      onShowTips: onShowTips,
      onReset: () => events.add('reset'),
      onClose: () => events.add('close'),
    );

    final page = find.byKey(const ValueKey('page'));
    final panel = find.byKey(const ValueKey('reader_settings_panel'));

    testBothViewports('shows only the page while closed', (tester, size) async {
      await pumpAt(tester, sheet(isOpen: false), size: size);
      expect(panel, findsNothing);
      expect(tester.getSize(page), tester.getSize(find.byType(Scaffold)));
    });

    testBothViewports('never covers the page, however many sections', (
      tester,
      size,
    ) async {
      await pumpAt(tester, sheet(sections: 8), size: size);
      final pageRect = tester.getRect(page);
      final panelRect = tester.getRect(panel);
      expect(pageRect.overlaps(panelRect), isFalse);
      if (size == narrowViewport) {
        expect(panelRect.top, greaterThanOrEqualTo(pageRect.top));
        expect(
          pageRect.height,
          greaterThanOrEqualTo(size.height / 2),
          reason: 'the top half of the page shows on a phone',
        );
      } else {
        expect(panelRect.left, greaterThanOrEqualTo(pageRect.right));
        expect(panelRect.width, QuarkReaderSettingsSheet.sideWidth);
        expect(pageRect.height, size.height);
      }
      expect(tester.takeException(), isNull);
    });

    testBothViewports('reset is reachable at the bottom of the scroll', (
      tester,
      size,
    ) async {
      await pumpAt(tester, sheet(sections: 8), size: size);
      final reset = find.byKey(const ValueKey('reader_reset'));
      await tester.ensureVisible(reset);
      await tester.pumpAndSettle();
      await tester.tap(reset);
      expect(events, ['reset']);
    });

    testWidgets('close calls back', (tester) async {
      await pumpAt(tester, sheet(), size: narrowViewport);
      await tester.tap(find.byKey(const ValueKey('reader_settings_close')));
      expect(events, ['close']);
    });

    testWidgets('Show reading tips shows when wired and calls back', (
      tester,
    ) async {
      final tips = find.byKey(const ValueKey('reader_show_tips'));
      await pumpAt(tester, sheet(), size: narrowViewport);
      expect(tips, findsNothing);

      await pumpAt(
        tester,
        sheet(onShowTips: () => events.add('tips')),
        size: narrowViewport,
      );
      await tester.ensureVisible(tips);
      await tester.pumpAndSettle();
      await tester.tap(tips);
      expect(events, ['tips']);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(
        tester,
        sheet(onShowTips: () => events.add('tips')),
        size: size,
      );
      await expectTapTargetGuidelines(tester);
    });

    testWidgets('exposes labeled slider, boldness, and panel controls', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpAt(
        tester,
        QuarkReaderSettingsSheet(
          isOpen: true,
          page: const SizedBox.expand(),
          sections: [
            QuarkReaderTextSizeControl(
              step: 6,
              stepCount: 12,
              onChanged: (_) {},
            ),
            QuarkReaderBoldnessControl(
              weights: const [
                FontWeight.w400,
                FontWeight.w500,
                FontWeight.w600,
                FontWeight.w700,
              ],
              selected: 1,
              onChanged: (_) {},
            ),
          ],
          onReset: () {},
          onClose: () {},
        ),
        size: wideViewport,
      );

      expect(
        tester.getSemantics(find.byKey(const ValueKey('reader_size_slider'))),
        matchesSemantics(
          isSlider: true,
          isFocusable: true,
          hasFocusAction: true,
          hasEnabledState: true,
          isEnabled: true,
          label: 'Text size',
          value: '7 of 12',
          increasedValue: '8 of 12',
          decreasedValue: '6 of 12',
          hasIncreaseAction: true,
          hasDecreaseAction: true,
        ),
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('reader_bold_1')))
            .getSemanticsData()
            .label,
        'Boldness 2 of 4',
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('reader_bold_1')))
            .getSemanticsData()
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('reader_settings_close')))
            .getSemanticsData()
            .tooltip,
        'Close',
      );
      semantics.dispose();
    });
  });

  /// #4916: the first-time reading tips overlay divides the page into its tap
  /// areas across all three tap layouts, fits narrow phones without clipping,
  /// dismisses on one tap, honors reduced motion, and announces once without
  /// showing visually when a screen reader is active.
  group('QuarkReaderTips', () {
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
      expect(
        find.byKey(const ValueKey('reader_tips_area_jump')),
        findsOneWidget,
      );
      expect(
        find.text('Scroll to turn pages, or pinch to zoom'),
        findsOneWidget,
      );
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

    testWidgets(
      'appears and dismisses without motion when animations disabled',
      (tester) async {
        Widget buildTree(bool visible) => MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: MediaQuery(
            data: const MediaQueryData(
              size: wideViewport,
              disableAnimations: true,
            ),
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
      },
    );

    testWidgets('honors platform reduceMotion without motion', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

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
          QuarkReaderTips.announcementFor(
            tapLayout: ReaderTapLayout.leftHanded,
          ),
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

    testLargeText('fits every label', (tester, size) async {
      await pumpAt(tester, QuarkReaderTips(onDismiss: () {}), size: size);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, QuarkReaderTips(onDismiss: () {}), size: size);
      await tester.pumpAndSettle();
      await expectTapTargetGuidelines(tester);
    });
  });
}
