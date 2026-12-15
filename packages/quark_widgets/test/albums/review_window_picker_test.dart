import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('wraps every window without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ReviewWindowPicker(days: 30, allowOff: true, onChanged: (_) {}),
      size: size,
    );
    expect(tester.takeException(), isNull);
    for (final label in [
      'Not used',
      '1 week',
      '2 weeks',
      '1 month',
      '2 months',
      '3 months',
      'Until I remove them',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    final month = find.byKey(const ValueKey('review_window_30'));
    expect(tester.widget<ChoiceChip>(month).selected, isTrue);
  });

  testWidgets('hands back the window picked', (tester) async {
    final picked = <int?>[];
    await pumpAt(
      tester,
      ReviewWindowPicker(days: 30, allowOff: true, onChanged: picked.add),
    );
    await tester.tap(find.byKey(const ValueKey('review_window_7')));
    await tester.tap(find.byKey(const ValueKey('review_window_0')));
    await tester.tap(find.byKey(const ValueKey('review_window_off')));
    expect(picked, [7, 0, null]);
  });

  testWidgets('leaves Not used out unless allowed', (tester) async {
    await pumpAt(tester, ReviewWindowPicker(days: 30, onChanged: (_) {}));
    expect(find.byKey(const ValueKey('review_window_off')), findsNothing);
  });

  testWidgets('shows a window it does not offer, chosen', (tester) async {
    await pumpAt(tester, ReviewWindowPicker(days: 45, onChanged: (_) {}));
    final custom = find.byKey(const ValueKey('review_window_45'));
    expect(find.text('45 days'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(custom).selected, isTrue);
  });
}
