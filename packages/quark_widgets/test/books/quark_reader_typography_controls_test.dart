import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// The font control: one button per font, its name drawn in that font, the
  /// chosen one filled and checked, each calling back with its font.
  group('QuarkReaderFontControl', () {
    late List<BookFont> picked;

    setUp(() => picked = []);

    Widget control(BookFont selected) => SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: QuarkReaderFontControl(
        fonts: BookFont.values,
        selected: selected,
        onChanged: picked.add,
      ),
    );

    testBothViewports('each button calls back with its font', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(BookFont.newsreader), size: size);
      for (final font in BookFont.values) {
        final button = find.byKey(ValueKey('reader_font_${font.name}'));
        await tester.ensureVisible(button);
        await tester.tap(button);
      }
      expect(picked, BookFont.values);
      expect(tester.takeException(), isNull);
    });

    testWidgets('fills and checks the chosen font', (tester) async {
      await pumpAt(tester, control(BookFont.openDyslexic));
      expect(
        tester.widget(find.byKey(const ValueKey('reader_font_openDyslexic'))),
        isA<FilledButton>(),
      );
      expect(find.byType(FilledButton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('reader_font_openDyslexic')),
          matching: find.byIcon(QuarkIcons.check),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(QuarkIcons.check), findsOneWidget);
      expect(
        tester.getSemantics(
          find.byKey(const ValueKey('reader_font_openDyslexic')),
        ),
        matchesSemantics(
          isSelected: true,
          hasSelectedState: true,
          isButton: true,
          hasTapAction: true,
          label: 'OpenDyslexic. Made for readers with dyslexia',
        ),
      );
    });

    testWidgets('draws each name in its own font', (tester) async {
      await pumpAt(tester, control(BookFont.newsreader));
      for (final font in BookFont.values) {
        final name = tester.widget<Text>(find.text(font.label));
        expect(name.style?.fontFamily, font.fontFamily);
      }
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, control(BookFont.literata), size: size);
      await expectTapTargetGuidelines(tester);
    });

    testTextScales('holds together', (tester, size) async {
      await pumpAt(tester, control(BookFont.literata), size: size);
      await expectHoldsTogether(tester, size);
    });
  });

  /// The text size control: each button and the slider call back with the
  /// next step, and the ends of the table disable their button.
  group('QuarkReaderTextSizeControl', () {
    late List<int> steps;

    setUp(() => steps = []);

    Widget control(int step) => Padding(
      padding: const EdgeInsets.all(24),
      child: QuarkReaderTextSizeControl(
        step: step,
        stepCount: 13,
        onChanged: steps.add,
      ),
    );

    final down = find.byKey(const ValueKey('reader_size_down'));
    final up = find.byKey(const ValueKey('reader_size_up'));
    final slider = find.byKey(const ValueKey('reader_size_slider'));

    testBothViewports('A− and A+ call back with the next step', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(4), size: size);
      await tester.tap(down);
      await tester.tap(up);
      expect(steps, [3, 5]);
      expect(find.text('Size 5 of 13'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('the slider calls back with the step under the thumb', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(0), size: size);
      final rect = tester.getRect(slider);
      await tester.tapAt(Offset(rect.right - 12, rect.center.dy));
      expect(steps.last, 12);
    });

    testWidgets('the ends of the table disable their button', (tester) async {
      await pumpAt(tester, control(0));
      await tester.tap(down);
      expect(steps, isEmpty);
      await pumpAt(tester, control(12));
      await tester.tap(up);
      expect(steps, isEmpty);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, control(4), size: size);
      await expectTapTargetGuidelines(tester);
    });

    testWidgets('holds together at the largest system text', (tester) async {
      await pumpAt(
        tester,
        MediaQuery.withClampedTextScaling(
          minScaleFactor: 2,
          maxScaleFactor: 2,
          child: control(4),
        ),
        size: narrowViewport,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'slider has a clear label and announces its value in words for a screen reader',
      (tester) async {
        final semantics = tester.ensureSemantics();

        await pumpAt(tester, control(6), size: narrowViewport);

        expect(
          tester.getSemantics(slider),
          matchesSemantics(
            isSlider: true,
            isFocusable: true,
            hasFocusAction: true,
            hasEnabledState: true,
            isEnabled: true,
            label: 'Text size',
            value: '7 of 13',
            increasedValue: '8 of 13',
            decreasedValue: '6 of 13',
            hasIncreaseAction: true,
            hasDecreaseAction: true,
          ),
        );

        final sliderNode = tester.getSemantics(slider);
        tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
          sliderNode.id,
          SemanticsAction.increase,
        );
        await tester.pump();
        expect(steps, [7]);

        final downData = tester
            .getSemantics(
              find.descendant(of: down, matching: find.byType(OutlinedButton)),
            )
            .getSemanticsData();
        expect(downData.label, 'Smaller text');
        final upData = tester
            .getSemantics(
              find.descendant(of: up, matching: find.byType(OutlinedButton)),
            )
            .getSemanticsData();
        expect(upData.label, 'Larger text');

        expect(
          tester.getSemantics(find.text('Text size')),
          matchesSemantics(label: 'Text size', isHeader: true),
        );
        semantics.dispose();
      },
    );
  });

  /// The boldness control: one button per weight, drawn in that weight, the
  /// chosen one filled, each calling back with its step.
  group('QuarkReaderBoldnessControl', () {
    const weights = [
      FontWeight.w400,
      FontWeight.w500,
      FontWeight.w600,
      FontWeight.w700,
    ];
    late List<int> steps;

    setUp(() => steps = []);

    Widget control(int selected) => Padding(
      padding: const EdgeInsets.all(24),
      child: QuarkReaderBoldnessControl(
        weights: weights,
        selected: selected,
        onChanged: steps.add,
      ),
    );

    testBothViewports('each button calls back with its step', (
      tester,
      size,
    ) async {
      await pumpAt(tester, control(0), size: size);
      for (var step = 0; step < weights.length; step++) {
        await tester.tap(find.byKey(ValueKey('reader_bold_$step')));
      }
      expect(steps, [0, 1, 2, 3]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('fills the chosen weight and draws each in its weight', (
      tester,
    ) async {
      await pumpAt(tester, control(2));
      expect(
        find.descendant(
          of: find.byType(FilledButton),
          matching: find.text('Aa'),
        ),
        findsOneWidget,
      );
      expect(
        tester.widget(find.byKey(const ValueKey('reader_bold_2'))),
        isA<FilledButton>(),
      );
      final drawn = tester
          .widgetList<Text>(find.text('Aa'))
          .map((text) => text.style?.fontWeight)
          .toList();
      expect(drawn, weights);
    });

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, control(1), size: size);
      await expectTapTargetGuidelines(tester);
    });
  });

  /// The "Layout" section in the reader's "Text and page" panel (#4856): every
  /// control calls back with its chosen value, highlights its selection with a
  /// visual preview, survives narrow viewports and 200% text, and meets tap
  /// target guidelines.
  group('QuarkReaderLayoutSection', () {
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
  });

  /// Tests `QuarkReaderStylesSection` (#4863): built-in and saved style chips,
  /// edited state with "Update style", save/rename/delete callbacks, keys,
  /// viewports, tooltips, and token usage.
  group('QuarkReaderStylesSection', () {
    final sampleStyles = [
      BookReaderStyleItem(
        id: 'standard',
        name: 'Standard',
        previewFaces: [
          (QuarkTokens.light.background, QuarkTokens.light.foreground),
          (QuarkTokens.dark.background, QuarkTokens.dark.foreground),
        ],
        isBuiltIn: true,
      ),
      const BookReaderStyleItem(
        id: 'night',
        name: 'Night',
        previewFaces: [(Color(0xFF000000), Color(0xFFC8A97E))],
        isBuiltIn: true,
      ),
      const BookReaderStyleItem(
        id: 'evening',
        name: 'Evening',
        previewFaces: [(Color(0xFFF4E6C9), Color(0xFF4A3520))],
      ),
      const BookReaderStyleItem(
        id: 'commute',
        name: 'Commute',
        previewFaces: [(Color(0xFFFFFFFF), Color(0xFF000000))],
        fontWeight: FontWeight.w700,
      ),
    ];

    testWidgets('renders every documented key and hides menus on built-ins', (
      tester,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: sampleStyles,
            selectedId: 'evening',
            onSelect: (_) {},
            onSaveAsStyle: () {},
            onRename: (_) {},
            onDelete: (_) {},
          ),
        ),
      );

      for (final style in sampleStyles) {
        expect(
          find.byKey(ValueKey('reader_style_${style.id}')),
          findsOneWidget,
        );
        if (style.isBuiltIn) {
          expect(
            find.byKey(ValueKey('reader_style_menu_${style.id}')),
            findsNothing,
          );
        } else {
          expect(
            find.byKey(ValueKey('reader_style_menu_${style.id}')),
            findsOneWidget,
          );
        }
      }
      expect(find.byKey(const ValueKey('reader_style_save')), findsOneWidget);
      expect(find.byKey(const ValueKey('reader_style_edited')), findsNothing);
      expect(find.byKey(const ValueKey('reader_style_update')), findsNothing);
    });

    testWidgets('fires onSelect and onSaveAsStyle once per tap', (
      tester,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: sampleStyles,
            selectedId: 'standard',
            onSelect: (id) => events.add('select:$id'),
            onSaveAsStyle: () => events.add('save'),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('reader_style_night')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('reader_style_save')));
      await tester.pump();

      expect(events, ['select:night', 'save']);
    });

    testWidgets('shows Edited and Update style when edited and updatable', (
      tester,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: sampleStyles,
            selectedId: 'evening',
            isEdited: true,
            onSelect: (_) {},
            onSaveAsStyle: () {},
            onUpdateSelected: () => events.add('update'),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('reader_style_edited')), findsOneWidget);
      expect(find.text('Edited'), findsOneWidget);
      expect(find.byKey(const ValueKey('reader_style_update')), findsOneWidget);
      expect(find.text('Update style'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reader_style_update')));
      await tester.pump();
      expect(events, ['update']);
    });

    testWidgets(
      'shows Edited without Update style when onUpdateSelected is null',
      (tester) async {
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: QuarkReaderStylesSection(
              styles: sampleStyles,
              selectedId: 'night',
              isEdited: true,
              onSelect: (_) {},
              onSaveAsStyle: () {},
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('reader_style_edited')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('reader_style_update')), findsNothing);
      },
    );

    testWidgets('fires rename and delete from saved style menu', (
      tester,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: sampleStyles,
            selectedId: 'evening',
            onSelect: (_) {},
            onRename: (id) => events.add('rename:$id'),
            onDelete: (id) => events.add('delete:$id'),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('reader_style_menu_evening')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('reader_style_rename_evening')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('reader_style_menu_commute')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('reader_style_delete_commute')),
      );
      await tester.pumpAndSettle();

      expect(events, ['rename:evening', 'delete:commute']);
    });

    testWidgets(
      'shows loader when busy, limit note at limit, and caller error',
      (tester) async {
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: QuarkReaderStylesSection(
              styles: sampleStyles,
              isBusy: true,
              atLimit: true,
              error: "Couldn't save your styles.",
              onSelect: (_) {},
              onSaveAsStyle: () {},
            ),
          ),
        );

        expect(find.byType(QuarkLoader), findsOneWidget);
        expect(
          find.text('You have reached the limit of 20 saved styles.'),
          findsOneWidget,
        );
        expect(find.text("Couldn't save your styles."), findsOneWidget);
        final saveButton = tester.widget<ButtonStyleButton>(
          find.byKey(const ValueKey('reader_style_save')),
        );
        expect(saveButton.onPressed, isNull);
      },
    );

    testWidgets('disables Save button when onSaveAsStyle is omitted', (
      tester,
    ) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: sampleStyles,
            onSelect: (_) {},
          ),
        ),
      );

      final saveButton = tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey('reader_style_save')),
      );
      expect(saveButton.onPressed, isNull);
    });

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: chip colors come from QuarkTokens', (tester) async {
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: QuarkReaderStylesSection(
              styles: sampleStyles,
              selectedId: 'evening',
              onSelect: (_) {},
            ),
          ),
          brightness: brightness,
        );

        expect(tester.takeException(), isNull);
        final unselected = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('reader_style_night')),
        );
        final selected = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('reader_style_evening')),
        );
        expect((unselected.decoration as BoxDecoration).color, tokens.card);
        expect(
          (selected.decoration as BoxDecoration).color,
          tokens.primary.withValues(alpha: 0.12),
        );
      });
    }

    testBothViewports('lays out cleanly with long names and 25 styles', (
      tester,
      size,
    ) async {
      final many = [
        ...sampleStyles,
        for (var i = 0; i < 21; i++)
          BookReaderStyleItem(
            id: 'extra-$i',
            name: 'Weekend reading style $i ' * 5,
            previewFaces: const [(Color(0xFFF8F4EA), Color(0xFF2B2924))],
          ),
      ];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: QuarkReaderStylesSection(
            styles: many,
            selectedId: 'extra-0',
            isEdited: true,
            onSelect: (_) {},
            onSaveAsStyle: () {},
            onUpdateSelected: () {},
            onRename: (_) {},
            onDelete: (_) {},
          ),
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
    });
  });
}
