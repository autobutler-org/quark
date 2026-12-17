import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The "Layout" section in the reader's "Text and page" panel (#4856): every
/// control calls back with its chosen value, highlights its selection with a
/// visual preview, survives narrow viewports and 200% text, and meets tap
/// target guidelines.
void main() {
  const letterSpacings = [0.0, 0.5, 1.2, 2.4];
  const wordSpacings = [0.0, 1.5, 3.5, 6.0];

  late List<int> lineSpacingSteps;
  late List<int> marginSteps;
  late List<BookParagraphStyle> paragraphStyles;
  late List<BookTextAlign> textAligns;
  late List<int> letterSpacingSteps;
  late List<int> wordSpacingSteps;

  setUp(() {
    lineSpacingSteps = [];
    marginSteps = [];
    paragraphStyles = [];
    textAligns = [];
    letterSpacingSteps = [];
    wordSpacingSteps = [];
  });

  Widget section({
    int lineSpacingStep = 2,
    int marginStep = 2,
    BookParagraphStyle paragraphStyle = BookParagraphStyle.gap,
    BookTextAlign textAlign = BookTextAlign.left,
    int letterSpacingStep = 0,
    int wordSpacingStep = 0,
    double padding = 24,
  }) => SingleChildScrollView(
    padding: EdgeInsets.all(padding),
    child: QuarkReaderLayoutSection(
      lineSpacingStep: lineSpacingStep,
      lineSpacingCount: 5,
      onLineSpacingChanged: lineSpacingSteps.add,
      marginStep: marginStep,
      marginCount: 5,
      onMarginChanged: marginSteps.add,
      paragraphStyle: paragraphStyle,
      onParagraphStyleChanged: paragraphStyles.add,
      textAlign: textAlign,
      onTextAlignChanged: textAligns.add,
      letterSpacings: letterSpacings,
      letterSpacingStep: letterSpacingStep,
      onLetterSpacingChanged: letterSpacingSteps.add,
      wordSpacings: wordSpacings,
      wordSpacingStep: wordSpacingStep,
      onWordSpacingChanged: wordSpacingSteps.add,
    ),
  );

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pump();
  }

  testBothViewports('every control calls back without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(tester, section(padding: 16), size: size);

    for (var step = 0; step < 5; step++) {
      await tapKey(tester, 'reader_line_spacing_$step');
    }
    for (var step = 0; step < 5; step++) {
      await tapKey(tester, 'reader_margin_$step');
    }
    await tapKey(tester, 'reader_paragraph_gap');
    await tapKey(tester, 'reader_paragraph_indent');
    await tapKey(tester, 'reader_align_left');
    await tapKey(tester, 'reader_align_justify');
    for (var step = 0; step < letterSpacings.length; step++) {
      await tapKey(tester, 'reader_letter_spacing_$step');
    }
    for (var step = 0; step < wordSpacings.length; step++) {
      await tapKey(tester, 'reader_word_spacing_$step');
    }

    expect(lineSpacingSteps, [0, 1, 2, 3, 4]);
    expect(marginSteps, [0, 1, 2, 3, 4]);
    expect(paragraphStyles, [
      BookParagraphStyle.gap,
      BookParagraphStyle.indent,
    ]);
    expect(textAligns, [BookTextAlign.left, BookTextAlign.justify]);
    expect(letterSpacingSteps, [0, 1, 2, 3]);
    expect(wordSpacingSteps, [0, 1, 2, 3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fills each chosen option and draws live spacing samples', (
    tester,
  ) async {
    await pumpAt(
      tester,
      section(
        lineSpacingStep: 3,
        marginStep: 4,
        paragraphStyle: BookParagraphStyle.indent,
        textAlign: BookTextAlign.justify,
        letterSpacingStep: 2,
        wordSpacingStep: 1,
      ),
    );

    expect(
      tester.widget(find.byKey(const ValueKey('reader_line_spacing_3'))),
      isA<FilledButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_line_spacing_0'))),
      isA<OutlinedButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_margin_4'))),
      isA<FilledButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_paragraph_indent'))),
      isA<FilledButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_align_justify'))),
      isA<FilledButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_letter_spacing_2'))),
      isA<FilledButton>(),
    );
    expect(
      tester.widget(find.byKey(const ValueKey('reader_word_spacing_1'))),
      isA<FilledButton>(),
    );

    final drawnLetters = tester
        .widgetList<Text>(find.text('abc'))
        .map((text) => text.style?.letterSpacing)
        .toList();
    expect(drawnLetters, letterSpacings);

    final drawnWords = tester
        .widgetList<Text>(find.text('a b'))
        .map((text) => text.style?.wordSpacing)
        .toList();
    expect(drawnWords, wordSpacings);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, section(), size: size);
    await expectTapTargetGuidelines(tester);
    await tester.ensureVisible(
      find.byKey(const ValueKey('reader_word_spacing_0')),
    );
    await tester.pumpAndSettle();
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together at large system text', (tester, size) async {
    await pumpAt(tester, section(padding: 16), size: size);
    await expectHoldsTogether(tester, size);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from the tokens', (tester) async {
      await pumpAt(tester, section(), brightness: brightness);
      expect(tester.takeException(), isNull);
      final divider = tester.widget<Divider>(find.byType(Divider));
      expect(divider.color, tokens.border);
    });
  }
}
