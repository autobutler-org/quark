import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The side-by-side view: both panes under their labels, side by side on a
/// wide screen and stacked on a phone.
void main() {
  Future<void> pumpView(WidgetTester tester, Size size) => pumpAt(
    tester,
    const SideBySideCompare(
      beforeLabel: 'Oct 9, 2026, 8:00 AM',
      afterLabel: 'Now',
      before: ColoredBox(key: ValueKey('old'), color: Color(0xFF000000)),
      after: ColoredBox(key: ValueKey('new'), color: Color(0xFFFFFFFF)),
    ),
    size: size,
  );

  testBothViewports('shows both sides under their labels', (
    tester,
    size,
  ) async {
    await pumpView(tester, size);

    expect(find.byKey(const ValueKey('side_by_side_compare')), findsOneWidget);
    expect(find.text('Oct 9, 2026, 8:00 AM'), findsOneWidget);
    expect(find.text('Now'), findsOneWidget);
    expect(find.byKey(const ValueKey('old')), findsOneWidget);
    expect(find.byKey(const ValueKey('new')), findsOneWidget);

    final before = tester.getRect(
      find.byKey(const ValueKey('side_by_side_before')),
    );
    final after = tester.getRect(
      find.byKey(const ValueKey('side_by_side_after')),
    );
    if (size.width < SideBySideCompare.breakpoint) {
      expect(after.top, greaterThanOrEqualTo(before.bottom), reason: 'stacked');
      expect(before.width, after.width);
    } else {
      expect(after.left, greaterThanOrEqualTo(before.right), reason: 'a row');
      expect(before.height, after.height);
    }
    expect(before.size, after.size, reason: 'each side gets half');
    expect(tester.takeException(), isNull);
  });

  testLargeText('lays out without clipping', (tester, size) async {
    await pumpView(tester, size);

    expect(tester.takeException(), isNull);
  });
}
