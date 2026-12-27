import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget controls(List<String> events) => SingleChildScrollView(
    child: CollageControls(
      layouts: CollageLayout.forPhotos(9),
      layout: CollageLayout.all.first,
      onLayoutChanged: (l) => events.add('layout ${l.id}'),
      aspect: CollageAspect.square,
      onAspectChanged: (a) => events.add('aspect ${a.id}'),
      borderFraction: .02,
      onBorderChanged: (_) => events.add('border'),
      borderColors: const [
        (color: Color(0xFFFFFFFF), label: 'White'),
        (color: Color(0xFF000000), label: 'Black'),
      ],
      borderColor: const Color(0xFFFFFFFF),
      onBorderColorChanged: (c) => events.add('color ${c.toARGB32()}'),
    ),
  );

  testWidgets('reports each choice', (tester) async {
    final events = <String>[];
    await pumpAt(tester, controls(events));
    await tester.tap(find.byKey(const ValueKey('collage_layout_nine_grid')));
    await tester.tap(find.byKey(const ValueKey('collage_aspect_wide')));
    await tester.tap(find.byKey(const ValueKey('collage_border_color_1')));
    await tester.tap(find.byKey(const ValueKey('collage_border_width')));
    expect(events, [
      'layout nine_grid',
      'aspect wide',
      'color ${0xFF000000}',
      'border',
    ]);
  });

  testBothViewports('fits every layout and control', (tester, size) async {
    await pumpAt(tester, controls([]), size: size);
    for (final layout in CollageLayout.all) {
      expect(find.byKey(ValueKey('collage_layout_${layout.id}')), findsOne);
    }
    expect(find.byTooltip('Border width'), findsOneWidget);
    expect(find.byTooltip('Black border'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader hears what the slider sets', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, controls([]));

    expect(find.semantics.byValue('Border width 40%'), findsOne);
    semantics.dispose();
  });
}
