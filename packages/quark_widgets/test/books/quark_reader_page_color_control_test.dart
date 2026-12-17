import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The page color section (#4859): a swatch per choice that calls back with
/// its id, Your own's one-tap colors, the contrast note, and the dim
/// pictures switch.
void main() {
  final palettes = QuarkReaderPalettes.standard.all;
  late List<String?> chosen;
  late List<Color> pages;
  late List<Color> texts;
  late List<bool> dims;

  setUp(() {
    chosen = [];
    pages = [];
    texts = [];
    dims = [];
  });

  Widget control({
    String? selected,
    Color page = const Color(0xFFFFF8E7),
    Color text = const Color(0xFF333333),
  }) => SingleChildScrollView(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderPageColorControl(
      palettes: palettes,
      selected: selected,
      onChanged: chosen.add,
      customPage: page,
      customText: text,
      onCustomPageChanged: pages.add,
      onCustomTextChanged: texts.add,
      dimPictures: true,
      onDimPicturesChanged: dims.add,
    ),
  );

  testBothViewports('each swatch calls back with its choice', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(selected: 'sepia'), size: size);
    for (final id in ['match', ...palettes.map((p) => p.id), 'custom']) {
      await tester.tap(find.byKey(ValueKey('reader_color_$id')));
    }
    expect(chosen, [null, ...palettes.map((p) => p.id), 'custom']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('marks the chosen swatch for a screen reader', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, control(selected: 'paper'));
    expect(
      tester.getSemantics(find.byKey(const ValueKey('reader_color_paper'))),
      isSemantics(label: 'Paper', isSelected: true, isButton: true),
    );
    expect(
      tester.getSemantics(find.byKey(const ValueKey('reader_color_match'))),
      isSemantics(label: 'Match the app', isSelected: false, isButton: true),
    );
    semantics.dispose();
  });

  testWidgets('Your own shows its colors only when chosen', (tester) async {
    await pumpAt(tester, control(selected: 'white'));
    expect(find.byKey(const ValueKey('reader_custom_page_0')), findsNothing);

    await pumpAt(tester, control(selected: QuarkReaderPalette.customId));
    await tester.tap(find.byKey(const ValueKey('reader_custom_page_0')));
    await tester.tap(find.byKey(const ValueKey('reader_custom_text_2')));
    expect(pages, [QuarkReaderPalette.customPageChoices[0].color]);
    expect(texts, [QuarkReaderPalette.customTextChoices[2].color]);
  });

  testWidgets('warns about a pair that is hard to read, without refusing', (
    tester,
  ) async {
    await pumpAt(tester, control(selected: QuarkReaderPalette.customId));
    expect(find.byKey(const ValueKey('reader_contrast_note')), findsNothing);

    await pumpAt(
      tester,
      control(
        selected: QuarkReaderPalette.customId,
        page: const Color(0xFFFFF9C4),
        text: const Color(0xFFFFE082),
      ),
    );
    expect(find.byKey(const ValueKey('reader_contrast_note')), findsOneWidget);
    // The colors can still be picked.
    await tester.tap(find.byKey(const ValueKey('reader_custom_text_0')));
    expect(texts, [QuarkReaderPalette.customTextChoices[0].color]);
  });

  testWidgets('the dim pictures switch calls back', (tester) async {
    await pumpAt(tester, control());
    await tester.tap(find.byKey(const ValueKey('reader_dim_pictures')));
    expect(dims, [false]);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      control(selected: QuarkReaderPalette.customId),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('fits at twice the text size', (tester, size) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAt(
      tester,
      control(selected: QuarkReaderPalette.customId),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
