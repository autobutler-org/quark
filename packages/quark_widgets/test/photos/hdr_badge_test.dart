import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testWidgets('a tap toggles, lit while on and struck through while off', (
    tester,
  ) async {
    var taps = 0;
    await pumpAt(
      tester,
      HdrBadge(on: true, onToggle: () => taps++),
      size: narrowViewport,
    );
    var text = tester.widget<Text>(find.text('HDR'));
    expect(text.style?.color, Colors.white);
    expect(text.style?.decoration, isNull);
    expect(find.byTooltip('Show in SDR'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('hdr_badge')));
    expect(taps, 1);

    await pumpAt(
      tester,
      HdrBadge(on: false, onToggle: () => taps++),
      size: narrowViewport,
    );
    text = tester.widget<Text>(find.text('HDR'));
    expect(text.style?.decoration, TextDecoration.lineThrough);
    expect(find.byTooltip('Show in HDR'), findsOneWidget);
  });

  testWidgets('without a toggle it only marks the photo, with its reason', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const HdrBadge(unavailableMessage: 'This screen shows it in SDR.'),
      size: narrowViewport,
    );
    expect(find.byKey(const ValueKey('hdr_badge')), findsNothing);
    expect(find.byTooltip('This screen shows it in SDR.'), findsOneWidget);
    final text = tester.widget<Text>(find.text('HDR'));
    expect(text.style?.color, Colors.white54);
    expect(text.style?.decoration, isNull);
  });

  testWidgets('keeps its scrim and white text in the light theme', (
    tester,
  ) async {
    await pumpAt(
      tester,
      HdrBadge(onToggle: () {}),
      size: narrowViewport,
      brightness: Brightness.light,
    );
    expect(tester.widget<Text>(find.text('HDR')).style?.color, Colors.white);
    final container = tester.widget<Container>(
      find.ancestor(of: find.text('HDR'), matching: find.byType(Container)),
    );
    expect((container.decoration! as BoxDecoration).color, Colors.black54);
  });
}
