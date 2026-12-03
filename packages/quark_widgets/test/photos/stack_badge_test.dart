import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testWidgets('a folded burst shows the stack glyph and its count', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const StackBadge(kind: PhotoStackKind.burst, count: 20),
      size: narrowViewport,
    );

    expect(find.text('20'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.photo_stack), findsOneWidget);
  });

  testWidgets('a folded pair reads RAW', (tester) async {
    await pumpAt(
      tester,
      const StackBadge(kind: PhotoStackKind.raw, count: 2),
      size: narrowViewport,
    );

    expect(find.text('RAW'), findsOneWidget);
  });

  testWidgets('an open stack shows the fold glyph and its count', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const StackBadge(kind: PhotoStackKind.raw, count: 2, expanded: true),
      size: narrowViewport,
    );

    expect(find.text('2'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.unfold_less), findsOneWidget);
  });

  testWidgets('reports a tap', (tester) async {
    var taps = 0;
    await pumpAt(
      tester,
      StackBadge(kind: PhotoStackKind.burst, count: 3, onTap: () => taps++),
      size: narrowViewport,
    );

    await tester.tap(find.byType(StackBadge));
    expect(taps, 1);
  });

  testWidgets('is named for a screen reader, as a button only with onTap', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(
      tester,
      StackBadge(kind: PhotoStackKind.burst, count: 3, onTap: () {}),
      size: narrowViewport,
    );
    expect(
      tester.getSemantics(find.byType(StackBadge)),
      matchesSemantics(
        label: 'Stack of 3 photos, expand',
        isButton: true,
        hasTapAction: true,
      ),
    );

    await pumpAt(
      tester,
      const StackBadge(kind: PhotoStackKind.raw, count: 2),
      size: narrowViewport,
    );
    expect(
      tester.getSemantics(find.byType(StackBadge)),
      matchesSemantics(label: 'RAW and JPEG pair, expand'),
    );
    handle.dispose();
  });

  testWidgets('keeps its scrim and white text in the light theme', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const StackBadge(kind: PhotoStackKind.burst, count: 4),
      size: narrowViewport,
      brightness: Brightness.light,
    );

    expect(tester.widget<Text>(find.text('4')).style?.color, Colors.white);
  });

  testWidgets('given onTap it is a 48dp target, the chip in its corner', (
    tester,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: StackBadge(kind: PhotoStackKind.burst, count: 3, onTap: () {}),
      ),
      size: narrowViewport,
    );

    final size = tester.getSize(find.byType(StackBadge));
    expect(size.width, greaterThanOrEqualTo(kMinInteractiveDimension));
    expect(size.height, greaterThanOrEqualTo(kMinInteractiveDimension));
    await expectTapTargetGuidelines(tester);
  });
}
