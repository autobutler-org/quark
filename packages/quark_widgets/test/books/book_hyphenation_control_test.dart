import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Tests `QuarkReaderHyphenationControl` (#4858): plain-language copy across
/// alignment, language, and platform states, callback wiring, narrow/wide
/// viewports, large system text, tap targets, and theme tokens.
void main() {
  testBothViewports('renders active justified switch and calls back cleanly', (
    tester,
    size,
  ) async {
    final values = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkReaderHyphenationControl(
          enabled: true,
          textAlign: BookTextAlign.justify,
          onChanged: values.add,
        ),
      ),
      size: size,
    );

    expect(find.text('Hyphenate words'), findsOneWidget);
    expect(find.text('Split long words at the end of a line'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader_hyphenate_switch')));
    await tester.pump();

    expect(values, [false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disables switch with honest caption when alignment is Left', (
    tester,
  ) async {
    final values = <bool>[];
    await pumpAt(
      tester,
      QuarkReaderHyphenationControl(
        enabled: true,
        textAlign: BookTextAlign.left,
        onChanged: values.add,
      ),
    );

    expect(find.text('Used when alignment is Justified'), findsOneWidget);
    final tile = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('reader_hyphenate_switch')),
    );
    expect(tile.onChanged, isNull);

    await tester.tap(find.byKey(const ValueKey('reader_hyphenate_switch')));
    await tester.pump();
    expect(values, isEmpty);
  });

  testWidgets(
    'keeps switch interactive with quiet caption for unsupported book language',
    (tester) async {
      final values = <bool>[];
      await pumpAt(
        tester,
        QuarkReaderHyphenationControl(
          enabled: true,
          textAlign: BookTextAlign.justify,
          availability: BookHyphenationAvailability.unsupportedLanguage,
          onChanged: values.add,
        ),
      );

      expect(
        find.text("Not available for this book's language"),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('reader_hyphenate_switch')));
      await tester.pump();
      expect(values, [false]);
    },
  );

  testWidgets('disables switch with browser caption on unsupported platform', (
    tester,
  ) async {
    final values = <bool>[];
    await pumpAt(
      tester,
      QuarkReaderHyphenationControl(
        enabled: true,
        textAlign: BookTextAlign.justify,
        availability: BookHyphenationAvailability.unsupportedPlatform,
        onChanged: values.add,
      ),
    );

    expect(find.text('Not available in the browser yet'), findsOneWidget);
    final tile = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('reader_hyphenate_switch')),
    );
    expect(tile.onChanged, isNull);
  });

  testBothViewports('meets tap target guidelines inside layout section', (
    tester,
    size,
  ) async {
    final toggled = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkReaderLayoutSection(
          lineSpacingStep: 2,
          lineSpacingCount: 5,
          onLineSpacingChanged: (_) {},
          marginStep: 2,
          marginCount: 5,
          onMarginChanged: (_) {},
          paragraphStyle: BookParagraphStyle.gap,
          onParagraphStyleChanged: (_) {},
          textAlign: BookTextAlign.justify,
          onTextAlignChanged: (_) {},
          hyphenate: true,
          onHyphenateChanged: toggled.add,
          letterSpacings: const [0, 0.5, 1.2, 2.4],
          letterSpacingStep: 0,
          onLetterSpacingChanged: (_) {},
          wordSpacings: const [0, 1.5, 3.5, 6.0],
          wordSpacingStep: 0,
          onWordSpacingChanged: (_) {},
        ),
      ),
      size: size,
    );

    final sw = find.byKey(const ValueKey('reader_hyphenate_switch'));
    await tester.ensureVisible(sw);
    await tester.pumpAndSettle();
    await expectTapTargetGuidelines(tester);

    await tester.tap(sw);
    await tester.pump();
    expect(toggled, [false]);
  });

  testTextScales('holds together at large system text', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: QuarkReaderHyphenationControl(
          enabled: true,
          textAlign: BookTextAlign.justify,
          onChanged: (_) {},
        ),
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
