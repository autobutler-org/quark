import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The text size control: each button and the slider call back with the
/// next step, and the ends of the table disable their button.
void main() {
  late List<int> steps;

  setUp(() => steps = []);

  Widget control(int step) => Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderTextSizeControl(
      step: step,
      stepCount: 13,
      onChanged: steps.add,
    ),
  );

  final down = find.byKey(const ValueKey('reader_size_down'));
  final up = find.byKey(const ValueKey('reader_size_up'));
  final slider = find.byKey(const ValueKey('reader_size_slider'));

  testBothViewports('A− and A+ call back with the next step', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(4), size: size);
    await tester.tap(down);
    await tester.tap(up);
    expect(steps, [3, 5]);
    expect(find.text('Size 5 of 13'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('the slider calls back with the step under the thumb', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(0), size: size);
    final rect = tester.getRect(slider);
    await tester.tapAt(Offset(rect.right - 12, rect.center.dy));
    expect(steps.last, 12);
  });

  testWidgets('the ends of the table disable their button', (tester) async {
    await pumpAt(tester, control(0));
    await tester.tap(down);
    expect(steps, isEmpty);
    await pumpAt(tester, control(12));
    await tester.tap(up);
    expect(steps, isEmpty);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(4), size: size);
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('holds together at the largest system text', (tester) async {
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
    'slider has a clear label and announces its value in words for a screen reader',
    (tester) async {
      final semantics = tester.ensureSemantics();

      await pumpAt(tester, control(6), size: narrowViewport);

      expect(
        tester.getSemantics(slider),
        matchesSemantics(
          isSlider: true,
          isFocusable: true,
          hasFocusAction: true,
          hasEnabledState: true,
          isEnabled: true,
          label: 'Text size',
          value: '7 of 13',
          increasedValue: '8 of 13',
          decreasedValue: '6 of 13',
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
      expect(steps, [7]);

      final downData = tester
          .getSemantics(
            find.descendant(of: down, matching: find.byType(OutlinedButton)),
          )
          .getSemanticsData();
      expect(downData.label, 'Smaller text');
      final upData = tester
          .getSemantics(
            find.descendant(of: up, matching: find.byType(OutlinedButton)),
          )
          .getSemanticsData();
      expect(upData.label, 'Larger text');

      expect(
        tester.getSemantics(find.text('Text size')),
        matchesSemantics(label: 'Text size', isHeader: true),
      );
      semantics.dispose();
    },
  );
}
