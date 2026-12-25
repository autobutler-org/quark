import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests `QuarkReaderLightControl` (#4861, #5482): Warmth and optional
/// Brightness rows, step buttons and sliders, Match device action, disabled
/// bounds, touch target guidelines, 2x text scaling, and screen-reader
/// semantics.
void main() {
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
      onBrightnessChanged: brightnessStep != null ? brightnessSteps.add : null,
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

  testWidgets('disables Dimmer at 5% (step 0) and Brighter at 100% (step 10)', (
    tester,
  ) async {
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
  });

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
}
