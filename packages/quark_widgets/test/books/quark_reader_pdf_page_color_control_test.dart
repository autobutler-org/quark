import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The PDF page color section (#4904): Original, Sepia, and Dark swatches.
void main() {
  late List<PdfPageColor> chosen;

  setUp(() => chosen = []);

  Widget control({PdfPageColor selected = PdfPageColor.original}) =>
      SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: QuarkReaderPdfPageColorControl(
          selected: selected,
          onChanged: chosen.add,
        ),
      );

  testBothViewports('each swatch calls back with its choice', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(selected: PdfPageColor.sepia), size: size);
    for (final color in PdfPageColor.values) {
      await tester.tap(find.byKey(ValueKey('reader_pdf_color_${color.name}')));
    }
    expect(chosen, PdfPageColor.values);
    expect(tester.takeException(), isNull);
  });

  testWidgets('marks the chosen swatch for a screen reader', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, control(selected: PdfPageColor.dark));
    expect(
      tester.getSemantics(find.byKey(const ValueKey('reader_pdf_color_dark'))),
      isSemantics(label: 'Dark', isSelected: true, isButton: true),
    );
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('reader_pdf_color_original')),
      ),
      isSemantics(label: 'Original', isSelected: false, isButton: true),
    );
    semantics.dispose();
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(), size: size);
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('fits at twice the text size', (tester, size) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAt(tester, control(), size: size);
    expect(tester.takeException(), isNull);
  });
}
