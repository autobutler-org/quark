import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The PDF Page color section: Original, Sepia, and Dark swatches using
/// theme palettes.
void main() {
  late List<PdfPageColor> picked;

  setUp(() => picked = []);

  Widget control({PdfPageColor selected = PdfPageColor.original}) => Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderPdfPageColorControl(
      selected: selected,
      onChanged: picked.add,
    ),
  );

  testBothViewports('each page color swatch calls back with itself', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(), size: size);
    expect(find.text('Page color'), findsOneWidget);
    for (final color in PdfPageColor.values) {
      await tester.tap(find.byKey(ValueKey('reader_pdf_color_${color.name}')));
    }
    expect(picked, PdfPageColor.values);
    expect(tester.takeException(), isNull);
  });

  testWidgets('marks only the chosen swatch as selected in semantics', (
    tester,
  ) async {
    await pumpAt(tester, control(selected: PdfPageColor.dark));
    for (final color in PdfPageColor.values) {
      final node = tester.getSemantics(
        find.byKey(ValueKey('reader_pdf_color_${color.name}')),
      );
      expect(
        node.flagsCollection.isSelected,
        color == PdfPageColor.dark ? Tristate.isTrue : Tristate.isFalse,
        reason: color.name,
      );
    }
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(selected: PdfPageColor.sepia), size: size);
    await expectTapTargetGuidelines(tester);
  });
}
