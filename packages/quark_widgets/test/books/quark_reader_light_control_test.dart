import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests `QuarkReaderLightControl` (#4861): Cooler/Warmer buttons and slider
/// report the next warmth step, buttons disable at bounds, touch targets meet
/// guidelines, layout holds at 2x text scaling, and semantics announce plain
/// language values.
void main() {
  late List<int> steps;

  setUp(() => steps = []);

  Widget control(int step) => Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderLightControl(
      warmthStep: step,
      warmthStepCount: 11,
      onWarmthChanged: steps.add,
    ),
  );

  final down = find.byKey(const ValueKey('reader_warmth_down'));
  final up = find.byKey(const ValueKey('reader_warmth_up'));
  final slider = find.byKey(const ValueKey('reader_warmth_slider'));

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

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(4), size: size);
    await expectTapTargetGuidelines(tester);
    expect(tester.getSize(down), const Size.square(56));
    expect(tester.getSize(up), const Size.square(56));
  });

  testWidgets('holds together at 2x system text scale on narrow viewport', (
    tester,
  ) async {
    await pumpAt(
      tester,
      MediaQuery.withClampedTextScaling(
        minScaleFactor: 2,
        maxScaleFactor: 2,
        child: control(4),
      ),
      size: narrowViewport,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'slider and buttons expose plain-language semantics for screen readers',
    (tester) async {
      final semantics = tester.ensureSemantics();

      await pumpAt(tester, control(4), size: narrowViewport);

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

      final sliderNode = tester.getSemantics(slider);
      tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
        sliderNode.id,
        SemanticsAction.increase,
      );
      await tester.pump();
      expect(steps, [5]);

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

      expect(
        tester.getSemantics(find.text('Warmth')),
        matchesSemantics(label: 'Warmth', isHeader: true),
      );

      await pumpAt(tester, control(0), size: narrowViewport);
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

      semantics.dispose();
    },
  );
}
