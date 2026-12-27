import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// Tests `QuarkReaderLightControl` (#4861, #5482): Warmth and optional
  /// Brightness rows, step buttons and sliders, Match device action, disabled
  /// bounds, touch target guidelines, 2x text scaling, and screen-reader
  /// semantics.
  group('QuarkReaderLightControl', () {
    late List<int> steps;
    late List<int> brightnessSteps;
    late int matchDeviceTaps;

    setUp(() {
      steps = [];
      brightnessSteps = [];
      matchDeviceTaps = 0;
    });

    Widget control(
      int step, {
      int? brightnessStep,
      bool isMatchingDevice = true,
    }) => Padding(
      padding: const EdgeInsets.all(24),
      child: QuarkReaderLightControl(
        warmthStep: step,
        warmthStepCount: 11,
        onWarmthChanged: steps.add,
        brightnessStep: brightnessStep ?? 5,
        isMatchingDevice: isMatchingDevice,
        onBrightnessChanged: brightnessStep != null
            ? brightnessSteps.add
            : null,
        onMatchDevice: brightnessStep != null ? () => matchDeviceTaps++ : null,
      ),
    );

    final down = find.byKey(const ValueKey('reader_warmth_down'));
    final up = find.byKey(const ValueKey('reader_warmth_up'));
    final slider = find.byKey(const ValueKey('reader_warmth_slider'));
    final brightnessDown = find.byKey(const ValueKey('reader_brightness_down'));
    final brightnessUp = find.byKey(const ValueKey('reader_brightness_up'));
    final brightnessSlider = find.byKey(
      const ValueKey('reader_brightness_slider'),
    );
    final brightnessAuto = find.byKey(const ValueKey('reader_brightness_auto'));

    testBothViewports('omits Brightness row when onBrightnessChanged is null', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(4), size: size);
      expect(find.text('Brightness'), findsNothing);
      expect(brightnessDown, findsNothing);
      expect(brightnessUp, findsNothing);
      expect(brightnessSlider, findsNothing);
      expect(brightnessAuto, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('Cooler and Warmer call back with the next step', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(4), size: size);
      await tester.tap(down);
      await tester.tap(up);
      expect(steps, [3, 5]);
      expect(find.text('4 of 10'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('shows Off at step 0 and slider reaches step 10', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(0), size: size);
      expect(find.text('Off'), findsOneWidget);
      final rect = tester.getRect(slider);
      await tester.tapAt(Offset(rect.right - 12, rect.center.dy));
      expect(steps.last, 10);
    });

    testWidgets('disables Cooler at 0 and Warmer at the top step', (
      tester,
    ) async {
      await pumpAt(tester, control(0));
      await tester.tap(down);
      expect(steps, isEmpty);

      await pumpAt(tester, control(10));
      await tester.tap(up);
      expect(steps, isEmpty);
    });

    testBothViewports(
      'Brightness row shows Device while matching device, steps brightness, and '
      'offers Match device when overridden',
      (tester, size) async {
        await pumpAt(
          tester,
          control(2, brightnessStep: 5, isMatchingDevice: true),
          size: size,
        );
        expect(find.text('Brightness'), findsOneWidget);
        expect(find.text('Device'), findsOneWidget);
        expect(brightnessAuto, findsNothing);

        await tester.tap(brightnessDown);
        await tester.tap(brightnessUp);
        expect(brightnessSteps, [4, 6]);

        await pumpAt(
          tester,
          control(2, brightnessStep: 4, isMatchingDevice: false),
          size: size,
        );
        expect(find.text('45%'), findsOneWidget);
        expect(brightnessAuto, findsOneWidget);

        await tester.tap(brightnessAuto);
        expect(matchDeviceTaps, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'disables Dimmer at 5% (step 0) and Brighter at 100% (step 10)',
      (tester) async {
        await pumpAt(
          tester,
          control(0, brightnessStep: 0, isMatchingDevice: false),
        );
        expect(find.text('5%'), findsOneWidget);
        await tester.tap(brightnessDown);
        expect(brightnessSteps, isEmpty);

        await pumpAt(
          tester,
          control(0, brightnessStep: 10, isMatchingDevice: false),
        );
        expect(find.text('100%'), findsOneWidget);
        await tester.tap(brightnessUp);
        expect(brightnessSteps, isEmpty);
      },
    );

    testBothViewports('meets tap target guidelines with both rows visible', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        control(4, brightnessStep: 4, isMatchingDevice: false),
        size: size,
      );
      await expectTapTargetGuidelines(tester);
      expect(tester.getSize(down), const Size.square(56));
      expect(tester.getSize(up), const Size.square(56));
      expect(tester.getSize(brightnessDown), const Size.square(56));
      expect(tester.getSize(brightnessUp), const Size.square(56));
      expect(tester.getSize(brightnessAuto).height, greaterThanOrEqualTo(48));
    });

    testWidgets('holds together at 2x system text scale on narrow viewport', (
      tester,
    ) async {
      await pumpAt(
        tester,
        MediaQuery.withClampedTextScaling(
          minScaleFactor: 2,
          maxScaleFactor: 2,
          child: SingleChildScrollView(
            child: control(4, brightnessStep: 4, isMatchingDevice: false),
          ),
        ),
        size: narrowViewport,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'sliders and buttons expose plain-language semantics for screen readers',
      (tester) async {
        final semantics = tester.ensureSemantics();

        await pumpAt(
          tester,
          control(4, brightnessStep: 4, isMatchingDevice: false),
          size: narrowViewport,
        );

        expect(
          tester.getSemantics(slider),
          matchesSemantics(
            isSlider: true,
            isFocusable: true,
            hasFocusAction: true,
            hasEnabledState: true,
            isEnabled: true,
            label: 'Warmth',
            value: '4 of 10',
            increasedValue: '5 of 10',
            decreasedValue: '3 of 10',
            hasIncreaseAction: true,
            hasDecreaseAction: true,
          ),
        );

        expect(
          tester.getSemantics(brightnessSlider),
          matchesSemantics(
            isSlider: true,
            isFocusable: true,
            hasFocusAction: true,
            hasEnabledState: true,
            isEnabled: true,
            label: 'Brightness',
            value: '45%',
            increasedValue: '55%',
            decreasedValue: '35%',
            hasIncreaseAction: true,
            hasDecreaseAction: true,
          ),
        );

        final sliderNode = tester.getSemantics(slider);
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          sliderNode.id,
          SemanticsAction.increase,
        );
        final brightnessNode = tester.getSemantics(brightnessSlider);
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          brightnessNode.id,
          SemanticsAction.decrease,
        );
        await tester.pump();
        expect(steps, [5]);
        expect(brightnessSteps, [3]);

        final downData = tester
            .getSemantics(
              find.descendant(of: down, matching: find.byType(OutlinedButton)),
            )
            .getSemanticsData();
        expect(downData.label, 'Cooler');
        final upData = tester
            .getSemantics(
              find.descendant(of: up, matching: find.byType(OutlinedButton)),
            )
            .getSemanticsData();
        expect(upData.label, 'Warmer');

        final dimData = tester
            .getSemantics(
              find.descendant(
                of: brightnessDown,
                matching: find.byType(OutlinedButton),
              ),
            )
            .getSemanticsData();
        expect(dimData.label, 'Dimmer screen');
        final brightData = tester
            .getSemantics(
              find.descendant(
                of: brightnessUp,
                matching: find.byType(OutlinedButton),
              ),
            )
            .getSemanticsData();
        expect(brightData.label, 'Brighter screen');

        expect(
          tester.getSemantics(find.text('Warmth')),
          matchesSemantics(label: 'Warmth', isHeader: true),
        );
        expect(
          tester.getSemantics(find.text('Brightness')),
          matchesSemantics(label: 'Brightness', isHeader: true),
        );

        await pumpAt(
          tester,
          control(0, brightnessStep: 5, isMatchingDevice: true),
          size: narrowViewport,
        );
        expect(
          tester.getSemantics(slider),
          matchesSemantics(
            isSlider: true,
            isFocusable: true,
            hasFocusAction: true,
            hasEnabledState: true,
            isEnabled: true,
            label: 'Warmth',
            value: 'Off',
            increasedValue: '1 of 10',
            decreasedValue: 'Off',
            hasIncreaseAction: true,
            hasDecreaseAction: true,
          ),
        );
        expect(
          tester.getSemantics(brightnessSlider),
          matchesSemantics(
            isSlider: true,
            isFocusable: true,
            hasFocusAction: true,
            hasEnabledState: true,
            isEnabled: true,
            label: 'Brightness',
            value: 'Device (55%)',
            increasedValue: '65%',
            decreasedValue: '45%',
            hasIncreaseAction: true,
            hasDecreaseAction: true,
          ),
        );

        semantics.dispose();
      },
    );
  });

  /// The Dark at night control (#4859): the switch, and the start and end
  /// times picked with the system time picker.
  group('QuarkReaderNightControl', () {
    late List<bool> switched;
    late List<TimeOfDay> starts;
    late List<TimeOfDay> ends;

    setUp(() {
      switched = [];
      starts = [];
      ends = [];
    });

    Widget control({required bool enabled}) => Padding(
      padding: const EdgeInsets.all(24),
      child: QuarkReaderNightControl(
        enabled: enabled,
        start: const TimeOfDay(hour: 21, minute: 0),
        end: const TimeOfDay(hour: 7, minute: 0),
        nightLabel: 'Black',
        onEnabledChanged: switched.add,
        onStartChanged: starts.add,
        onEndChanged: ends.add,
      ),
    );

    testWidgets('the switch calls back, and off hides the times', (
      tester,
    ) async {
      await pumpAt(tester, control(enabled: false));
      expect(find.byKey(const ValueKey('reader_night_start')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('reader_night')));
      expect(switched, [true]);
    });

    testBothViewports('says the times and the night color', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(enabled: true), size: size);
      expect(
        find.text('From 9:00 PM until 7:00 AM the page is Black.'),
        findsOne,
      );
      expect(find.text('From 9:00 PM'), findsOneWidget);
      expect(find.text('Until 7:00 AM'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a time button opens the time picker and reports the time', (
      tester,
    ) async {
      await pumpAt(tester, control(enabled: true));
      await tester.tap(find.byKey(const ValueKey('reader_night_start')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(starts, [const TimeOfDay(hour: 21, minute: 0)]);

      await tester.tap(find.byKey(const ValueKey('reader_night_end')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(ends, isEmpty);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, control(enabled: true), size: size);
      await expectTapTargetGuidelines(tester);
    });
  });

  /// The page color section (#4859): a swatch per choice that calls back with
  /// its id, Your own's one-tap colors, the contrast note, and the dim
  /// pictures switch.
  group('QuarkReaderPageColorControl', () {
    final palettes = QuarkReaderPalettes.standard.all;
    late List<String?> chosen;
    late List<Color> pages;
    late List<Color> texts;
    late List<bool> dims;

    setUp(() {
      chosen = [];
      pages = [];
      texts = [];
      dims = [];
    });

    Widget control({
      String? selected,
      Color page = const Color(0xFFFFF8E7),
      Color text = const Color(0xFF333333),
    }) => SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: QuarkReaderPageColorControl(
        palettes: palettes,
        selected: selected,
        onChanged: chosen.add,
        customPage: page,
        customText: text,
        onCustomPageChanged: pages.add,
        onCustomTextChanged: texts.add,
        dimPictures: true,
        onDimPicturesChanged: dims.add,
      ),
    );

    testBothViewports('each swatch calls back with its choice', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(selected: 'sepia'), size: size);
      for (final id in ['match', ...palettes.map((p) => p.id), 'custom']) {
        await tester.tap(find.byKey(ValueKey('reader_color_$id')));
      }
      expect(chosen, [null, ...palettes.map((p) => p.id), 'custom']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('marks the chosen swatch for a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpAt(tester, control(selected: 'paper'));
      expect(
        tester.getSemantics(find.byKey(const ValueKey('reader_color_paper'))),
        isSemantics(label: 'Paper', isSelected: true, isButton: true),
      );
      expect(
        tester.getSemantics(find.byKey(const ValueKey('reader_color_match'))),
        isSemantics(label: 'Match the app', isSelected: false, isButton: true),
      );
      semantics.dispose();
    });

    testWidgets('Your own shows its colors only when chosen', (tester) async {
      await pumpAt(tester, control(selected: 'white'));
      expect(find.byKey(const ValueKey('reader_custom_page_0')), findsNothing);

      await pumpAt(tester, control(selected: QuarkReaderPalette.customId));
      await tester.tap(find.byKey(const ValueKey('reader_custom_page_0')));
      await tester.tap(find.byKey(const ValueKey('reader_custom_text_2')));
      expect(pages, [QuarkReaderPalette.customPageChoices[0].color]);
      expect(texts, [QuarkReaderPalette.customTextChoices[2].color]);
    });

    testWidgets('warns about a pair that is hard to read, without refusing', (
      tester,
    ) async {
      await pumpAt(tester, control(selected: QuarkReaderPalette.customId));
      expect(find.byKey(const ValueKey('reader_contrast_note')), findsNothing);

      await pumpAt(
        tester,
        control(
          selected: QuarkReaderPalette.customId,
          page: const Color(0xFFFFF9C4),
          text: const Color(0xFFFFE082),
        ),
      );
      expect(
        find.byKey(const ValueKey('reader_contrast_note')),
        findsOneWidget,
      );
      // The colors can still be picked.
      await tester.tap(find.byKey(const ValueKey('reader_custom_text_0')));
      expect(texts, [QuarkReaderPalette.customTextChoices[0].color]);
    });

    testWidgets('the dim pictures switch calls back', (tester) async {
      await pumpAt(tester, control());
      await tester.tap(find.byKey(const ValueKey('reader_dim_pictures')));
      expect(dims, [false]);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(
        tester,
        control(selected: QuarkReaderPalette.customId),
        size: size,
      );
      await expectTapTargetGuidelines(tester);
    });

    testBothViewports('fits at twice the text size', (tester, size) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpAt(
        tester,
        control(selected: QuarkReaderPalette.customId),
        size: size,
      );
      expect(tester.takeException(), isNull);
    });
  });

  /// The Comfort section of the book reader's Aa panel (#4913): reading ruler
  /// switch, style, line height, palette-derived colors, and strength choices.
  group('QuarkReaderComfortControl', () {
    final toggle = find.byKey(const ValueKey('reader_ruler'));
    final tinted = find.byKey(const ValueKey('reader_ruler_style_tinted'));
    final dimmed = find.byKey(const ValueKey('reader_ruler_style_dimmed'));

    testBothViewports('hides ruler options while the switch is off', (
      tester,
      size,
    ) async {
      final changes = <ReadingRulerSettings>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkReaderComfortControl(
            settings: ReadingRulerSettings.off,
            onChanged: changes.add,
          ),
        ),
        size: size,
      );
      expect(find.text('Comfort'), findsOneWidget);
      expect(find.text('Reading ruler'), findsOneWidget);
      expect(tinted, findsNothing);
      expect(dimmed, findsNothing);

      await tester.tap(toggle);
      await tester.pump();
      expect(changes, [const ReadingRulerSettings(enabled: true)]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reports style, height, color, and strength changes', (
      tester,
    ) async {
      final changes = <ReadingRulerSettings>[];
      const initial = ReadingRulerSettings(enabled: true);
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkReaderComfortControl(
            settings: initial,
            palette: QuarkReaderPalettes.standard.sepia,
            onChanged: changes.add,
          ),
        ),
      );

      await tester.tap(dimmed);
      await tester.tap(find.byKey(const ValueKey('reader_ruler_lines_3')));
      await tester.tap(find.byKey(const ValueKey('reader_ruler_color_blue')));
      await tester.tap(
        find.byKey(const ValueKey('reader_ruler_strength_strong')),
      );
      await tester.pump();

      expect(changes, [
        initial.copyWith(style: ReadingRulerStyle.dimmed),
        initial.copyWith(lines: 3),
        initial.copyWith(color: ReadingRulerColor.blue),
        initial.copyWith(strength: ReadingRulerStrength.strong),
      ]);
    });

    testWidgets('emits every documented key when enabled', (tester) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkReaderComfortControl(
            settings: const ReadingRulerSettings(enabled: true),
            onChanged: (_) {},
          ),
        ),
      );
      expect(toggle, findsOneWidget);
      for (final style in ReadingRulerStyle.values) {
        expect(
          find.byKey(ValueKey('reader_ruler_style_${style.name}')),
          findsOneWidget,
        );
      }
      for (final lines in ReadingRulerSettings.lineChoices) {
        expect(
          find.byKey(ValueKey('reader_ruler_lines_$lines')),
          findsOneWidget,
        );
      }
      for (final color in ReadingRulerColor.values) {
        expect(
          find.byKey(ValueKey('reader_ruler_color_${color.name}')),
          findsOneWidget,
        );
      }
      for (final strength in ReadingRulerStrength.values) {
        expect(
          find.byKey(ValueKey('reader_ruler_strength_${strength.name}')),
          findsOneWidget,
        );
      }
    });

    for (final (label, brightness) in [
      ('dark', Brightness.dark),
      ('light', Brightness.light),
    ]) {
      testWidgets('$label: renders cleanly with theme tokens', (tester) async {
        await pumpAt(
          tester,
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: QuarkReaderComfortControl(
              settings: const ReadingRulerSettings(enabled: true),
              onChanged: (_) {},
            ),
          ),
          brightness: brightness,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testTextScales('holds together and meets tap target guidelines', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: QuarkReaderComfortControl(
            settings: const ReadingRulerSettings(enabled: true),
            palette: QuarkReaderPalettes.standard.paper,
            onChanged: (_) {},
          ),
        ),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  });

  /// Tests `QuarkReaderWarmthFilter` (#4861): bypassed with zero ColorFiltered
  /// overhead at 0.0, multiplicative color-temperature matrix when active, true
  /// black preservation, WCAG contrast on every built-in palette, and instant
  /// single-frame updates under reduced motion.
  group('QuarkReaderWarmthFilter', () {
    const steps = [0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0];

    test('bypasses ColorFiltered when warmth is 0.0 or negative', () {
      expect(QuarkReaderWarmthFilter.matrixFor(0.0), [
        1.0,
        0,
        0,
        0,
        0,
        0,
        1.0,
        0,
        0,
        0,
        0,
        0,
        1.0,
        0,
        0,
        0,
        0,
        0,
        1.0,
        0,
      ]);
      expect(
        QuarkReaderWarmthFilter.applyToColor(const Color(0xFFFFFFFF), 0.0),
        const Color(0xFFFFFFFF),
      );
      expect(
        QuarkReaderWarmthFilter.applyToColor(const Color(0xFF000000), 1.0),
        const Color(0xFF000000),
      );
    });

    test('every built-in palette keeps WCAG AAA body and AA link contrast', () {
      for (final palette in QuarkReaderPalettes.standard.all) {
        for (final w in steps) {
          final page = QuarkReaderWarmthFilter.applyToColor(palette.page, w);
          final text = QuarkReaderWarmthFilter.applyToColor(palette.text, w);
          final link = QuarkReaderWarmthFilter.applyToColor(palette.link, w);
          expect(
            contrastRatio(text, page),
            greaterThanOrEqualTo(7.0),
            reason: '${palette.id} body text at warmth $w',
          );
          expect(
            contrastRatio(link, page),
            greaterThanOrEqualTo(QuarkReaderPalette.minimumContrast),
            reason: '${palette.id} link at warmth $w',
          );
        }
      }
    });

    testBothViewports('renders child directly at 0.0 and wraps when active', (
      tester,
      size,
    ) async {
      final filterFinder = find.byKey(const ValueKey('reader_warmth_filter'));

      await pumpAt(
        tester,
        const QuarkReaderWarmthFilter(warmth: 0.0, child: Text('Chapter 1')),
        size: size,
      );
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(filterFinder, findsNothing);

      await pumpAt(
        tester,
        const QuarkReaderWarmthFilter(warmth: 0.5, child: Text('Chapter 1')),
        size: size,
      );
      expect(find.text('Chapter 1'), findsOneWidget);
      expect(filterFinder, findsOneWidget);
      final filtered = tester.widget<ColorFiltered>(filterFinder);
      expect(
        filtered.colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.5)),
      );
    });

    testWidgets('updates immediately in one frame under reduced motion', (
      tester,
    ) async {
      final filterFinder = find.byKey(const ValueKey('reader_warmth_filter'));

      await pumpAt(
        tester,
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: QuarkReaderWarmthFilter(warmth: 0.2, child: Text('Chapter 1')),
        ),
        size: narrowViewport,
      );
      expect(
        tester.widget<ColorFiltered>(filterFinder).colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.2)),
      );

      await pumpAt(
        tester,
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: QuarkReaderWarmthFilter(warmth: 0.9, child: Text('Chapter 1')),
        ),
        size: narrowViewport,
      );
      // Applied on the very first frame without any animation ticks.
      expect(
        tester.widget<ColorFiltered>(filterFinder).colorFilter,
        ColorFilter.matrix(QuarkReaderWarmthFilter.matrixFor(0.9)),
      );
    });
  });
}
