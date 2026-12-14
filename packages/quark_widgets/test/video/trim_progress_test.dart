import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The progress of a clip being saved in a viewer's bar: the loader before it
/// starts, a ring and a percentage once it has, and a Cancel that calls out
/// or is disabled.
void main() {
  final indicator = find.byKey(const ValueKey('trim_progress_indicator'));
  final cancel = find.byKey(const ValueKey('trim_progress_cancel'));

  Future<void> pump(
    WidgetTester tester, {
    required double? progress,
    VoidCallback? onCancel,
    Size size = wideViewport,
  }) => pumpAt(
    tester,
    Center(
      child: TrimProgress(progress: progress, onCancel: onCancel),
    ),
    size: size,
  );

  testBothViewports('shows the loader before the save starts', (
    tester,
    size,
  ) async {
    await pump(tester, progress: null, onCancel: () {}, size: size);

    expect(
      find.descendant(of: indicator, matching: find.byType(QuarkLoader)),
      findsOneWidget,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('fills the ring to the progress and names the percent', (
    tester,
    size,
  ) async {
    await pump(tester, progress: 0.426, onCancel: () {}, size: size);

    final ring = tester.widget<CircularProgressIndicator>(
      find.descendant(
        of: indicator,
        matching: find.byType(CircularProgressIndicator),
      ),
    );
    expect(ring.value, 0.426);
    expect(find.text('42%'), findsOneWidget);
    expect(cancel, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps a progress past the ends within 0 and 100%', (
    tester,
  ) async {
    await pump(tester, progress: 1.5, onCancel: () {});
    expect(find.text('100%'), findsOneWidget);

    await pump(tester, progress: -0.2, onCancel: () {});
    expect(find.text('0%'), findsOneWidget);
  });

  testWidgets('Cancel calls onCancel', (tester) async {
    var canceled = 0;
    await pump(tester, progress: 0.5, onCancel: () => canceled++);

    await tester.tap(cancel);
    await tester.pump();

    expect(canceled, 1);
  });

  testWidgets('a null onCancel disables Cancel', (tester) async {
    await pump(tester, progress: 0.5, onCancel: null);

    final button = tester.widget<ButtonStyleButton>(
      find.descendant(
        of: cancel,
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('reads as one labeled progress value', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, progress: 0.25, onCancel: () {});

    expect(
      tester.getSemantics(find.bySemanticsLabel('Saving clip')),
      matchesSemantics(label: 'Saving clip', value: '25%'),
    );
    semantics.dispose();
  });
}
