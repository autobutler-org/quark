import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The boldness control: one button per weight, drawn in that weight, the
/// chosen one filled, each calling back with its step.
void main() {
  const weights = [
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
  ];
  late List<int> steps;

  setUp(() => steps = []);

  Widget control(int selected) => Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderBoldnessControl(
      weights: weights,
      selected: selected,
      onChanged: steps.add,
    ),
  );

  testBothViewports('each button calls back with its step', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(0), size: size);
    for (var step = 0; step < weights.length; step++) {
      await tester.tap(find.byKey(ValueKey('reader_bold_$step')));
    }
    expect(steps, [0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fills the chosen weight and draws each in its weight', (
    tester,
  ) async {
    await pumpAt(tester, control(2));
    expect(
      find.descendant(of: find.byType(FilledButton), matching: find.text('Aa')),
      findsOneWidget,
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_bold_2'))),
      isA<FilledButton>(),
    );
    final drawn = tester
        .widgetList<Text>(find.text('Aa'))
        .map((text) => text.style?.fontWeight)
        .toList();
    expect(drawn, weights);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(1), size: size);
    await expectTapTargetGuidelines(tester);
  });
}
