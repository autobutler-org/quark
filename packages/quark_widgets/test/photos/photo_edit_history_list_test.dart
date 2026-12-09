import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const steps = ['Start', 'Shadows +30', 'Preset Warm', 'Tint -5'];

  testBothViewports('lists every step by name and fits', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoEditHistoryList(
          steps: steps,
          currentIndex: 2,
          onSelect: (_) {},
        ),
      ),
      size: size,
    );
    for (final (i, step) in steps.indexed) {
      expect(find.text(step), findsOneWidget);
      expect(
        find.byKey(ValueKey('photo_edit_history_step_$i')),
        findsOneWidget,
      );
    }
    final current = tester.widget<ListTile>(
      find.byKey(const ValueKey('photo_edit_history_step_2')),
    );
    expect(current.selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a step selects it, but not the one showing', (
    tester,
  ) async {
    final selected = <int>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoEditHistoryList(
          steps: steps,
          currentIndex: 2,
          onSelect: selected.add,
        ),
      ),
    );
    await tester.tap(find.text('Start'));
    await tester.tap(find.text('Tint -5'));
    await tester.tap(find.text('Preset Warm'));
    expect(selected, [0, 3]);
  });
}
