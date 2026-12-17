import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The way back after a jump in a book (#4846): its label, going back, and
/// dismissing it.
void main() {
  late List<String> events;

  setUp(() => events = []);

  Widget chip({String label = 'Back to Chapter 3'}) => Center(
    child: QuarkBookBackChip(
      label: label,
      onBack: () => events.add('back'),
      onDismiss: () => events.add('dismiss'),
    ),
  );

  testBothViewports('fits a long label on one line without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      chip(label: 'Back to ${'The Longest Chapter Name ' * 6}'),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(QuarkBookBackChip)).width,
      lessThanOrEqualTo(size.width),
    );
  });

  testWidgets('tapping the label goes back; the cross dismisses', (
    tester,
  ) async {
    await pumpAt(tester, chip(), size: narrowViewport);
    expect(find.text('Back to Chapter 3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_back')));
    await tester.tap(find.byKey(const ValueKey('book_back_dismiss')));
    expect(events, ['back', 'dismiss']);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, chip(), size: size);
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('announces the way back as a labeled button', (tester) async {
    final semantics = tester.ensureSemantics();

    await pumpAt(tester, chip(), size: narrowViewport);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('book_back'))),
      matchesSemantics(
        isButton: true,
        isFocusable: true,
        hasFocusAction: true,
        label: 'Back to Chapter 3',
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.byKey(const ValueKey('book_back_dismiss'))),
      matchesSemantics(
        isButton: true,
        tooltip: 'Dismiss',
        hasTapAction: true,
        isEnabled: true,
        hasEnabledState: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );
    semantics.dispose();
  });
}
