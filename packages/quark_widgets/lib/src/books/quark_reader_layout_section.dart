import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_hyphenation.dart';
import '../models/book_reader_style.dart';
import '../theme/quark_tokens.dart';
import 'book_hyphenation_control.dart';
import 'quark_reader_layout_section/reader_layout_choice_group.dart';
import 'quark_reader_layout_section/reader_layout_labeled_icon.dart';
import 'quark_reader_layout_section/reader_layout_sample_glyph.dart';

/// The "Layout" section in a book reader's "Text and page" panel (#4856):
/// controls for line spacing, margins, paragraph style (gap vs indented first
/// line), text alignment (left vs justified), letter spacing, and word spacing.
///
/// Each option previews its effect visually with a miniature diagram or
/// live-spaced text sample rather than raw numbers. The section holds no state
/// of its own; every tap calls back with the chosen step or enum value.
///
/// Key prefixes: `reader_line_spacing_<n>`, `reader_margin_<n>`,
/// `reader_paragraph_gap`, `reader_paragraph_indent`, `reader_align_left`,
/// `reader_align_justify`, `reader_hyphenate_switch`,
/// `reader_letter_spacing_<n>`, and `reader_word_spacing_<n>`.
///
/// ```dart
/// QuarkReaderLayoutSection(
///   lineSpacingStep: settings.lineHeightStep,
///   lineSpacingCount: ReaderConfig.lineHeights.length,
///   onLineSpacingChanged: controller.setLineHeightStep,
///   marginStep: settings.sideMarginStep,
///   marginCount: ReaderConfig.sideMargins.length,
///   onMarginChanged: controller.setSideMarginStep,
///   paragraphStyle: settings.paragraphStyle,
///   onParagraphStyleChanged: controller.setParagraphStyle,
///   textAlign: settings.textAlign,
///   onTextAlignChanged: controller.setTextAlign,
///   letterSpacings: ReaderConfig.letterSpacings,
///   letterSpacingStep: settings.letterSpacingStep,
///   onLetterSpacingChanged: controller.setLetterSpacingStep,
///   wordSpacings: ReaderConfig.wordSpacings,
///   wordSpacingStep: settings.wordSpacingStep,
///   onWordSpacingChanged: controller.setWordSpacingStep,
/// );
/// ```
class QuarkReaderLayoutSection extends StatelessWidget {
  /// Creates the layout controls section.
  const QuarkReaderLayoutSection({
    required this.lineSpacingStep,
    required this.lineSpacingCount,
    required this.onLineSpacingChanged,
    required this.marginStep,
    required this.marginCount,
    required this.onMarginChanged,
    required this.paragraphStyle,
    required this.onParagraphStyleChanged,
    required this.textAlign,
    required this.onTextAlignChanged,
    this.hyphenate = true,
    this.onHyphenateChanged,
    this.hyphenationAvailability = BookHyphenationAvailability.available,
    required this.letterSpacings,
    required this.letterSpacingStep,
    required this.onLetterSpacingChanged,
    required this.wordSpacings,
    required this.wordSpacingStep,
    required this.onWordSpacingChanged,
    this.label = 'Layout',
    super.key,
  }) : assert(lineSpacingCount >= 2, 'lineSpacingCount must be at least 2'),
       assert(
         lineSpacingStep >= 0 && lineSpacingStep < lineSpacingCount,
         'lineSpacingStep must be within lineSpacingCount',
       ),
       assert(marginCount >= 2, 'marginCount must be at least 2'),
       assert(
         marginStep >= 0 && marginStep < marginCount,
         'marginStep must be within marginCount',
       ),
       assert(letterSpacings.length >= 2, 'letterSpacings needs at least 2'),
       assert(
         letterSpacingStep >= 0 && letterSpacingStep < letterSpacings.length,
         'letterSpacingStep must be within letterSpacings',
       ),
       assert(wordSpacings.length >= 2, 'wordSpacings needs at least 2'),
       assert(
         wordSpacingStep >= 0 && wordSpacingStep < wordSpacings.length,
         'wordSpacingStep must be within wordSpacings',
       );

  /// The chosen line-spacing step, from 0 (tight) to `lineSpacingCount - 1`.
  final int lineSpacingStep;

  /// How many line-spacing steps to offer.
  final int lineSpacingCount;

  /// Called with the line-spacing step tapped.
  final ValueChanged<int> onLineSpacingChanged;

  /// The chosen margin step, from 0 (narrow) to `marginCount - 1`.
  final int marginStep;

  /// How many margin steps to offer.
  final int marginCount;

  /// Called with the margin step tapped.
  final ValueChanged<int> onMarginChanged;

  /// Whether paragraphs are separated by a gap or an indented first line.
  final BookParagraphStyle paragraphStyle;

  /// Called with the paragraph style tapped.
  final ValueChanged<BookParagraphStyle> onParagraphStyleChanged;

  /// Whether body text is left-aligned or justified.
  final BookTextAlign textAlign;

  /// Called with the text alignment tapped.
  final ValueChanged<BookTextAlign> onTextAlignChanged;

  /// Whether automatic hyphenation is enabled when [textAlign] is justified.
  final bool hyphenate;

  /// Called when the reader toggles the "Hyphenate words" switch; null hides
  /// the switch.
  final ValueChanged<bool>? onHyphenateChanged;

  /// Whether automatic hyphenation can run for the current book and platform.
  final BookHyphenationAvailability hyphenationAvailability;

  /// The letter-spacing values in logical pixels, drawn directly as samples.
  final List<double> letterSpacings;

  /// The chosen step in [letterSpacings].
  final int letterSpacingStep;

  /// Called with the letter-spacing step tapped.
  final ValueChanged<int> onLetterSpacingChanged;

  /// The word-spacing values in logical pixels, drawn directly as samples.
  final List<double> wordSpacings;

  /// The chosen step in [wordSpacings].
  final int wordSpacingStep;

  /// Called with the word-spacing step tapped.
  final ValueChanged<int> onWordSpacingChanged;

  /// The section heading above the layout controls.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingMd,
      children: [
        Divider(height: 1, color: tokens.border),
        Semantics(
          header: true,
          child: Text(
            label,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        ReaderLayoutChoiceGroup(
          label: 'Line spacing',
          choices: [
            for (var step = 0; step < lineSpacingCount; step++)
              ReaderLayoutChoice(
                buttonKey: ValueKey('reader_line_spacing_$step'),
                semanticsLabel: 'Line spacing ${step + 1} of $lineSpacingCount',
                selected: step == lineSpacingStep,
                onTap: () => onLineSpacingChanged(step),
                child: ReaderLayoutSampleGlyph.lineSpacing(
                  fraction: step / (lineSpacingCount - 1),
                ),
              ),
          ],
        ),
        ReaderLayoutChoiceGroup(
          label: 'Margins',
          choices: [
            for (var step = 0; step < marginCount; step++)
              ReaderLayoutChoice(
                buttonKey: ValueKey('reader_margin_$step'),
                semanticsLabel: 'Margins ${step + 1} of $marginCount',
                selected: step == marginStep,
                onTap: () => onMarginChanged(step),
                child: ReaderLayoutSampleGlyph.margin(
                  fraction: step / (marginCount - 1),
                ),
              ),
          ],
        ),
        ReaderLayoutChoiceGroup(
          label: 'Paragraphs',
          choices: [
            ReaderLayoutChoice(
              buttonKey: const ValueKey('reader_paragraph_gap'),
              semanticsLabel: 'Gap between paragraphs',
              selected: paragraphStyle == BookParagraphStyle.gap,
              onTap: () => onParagraphStyleChanged(BookParagraphStyle.gap),
              child: const ReaderLayoutLabeledIcon(
                icon: ReaderLayoutSampleGlyph.paragraphGap(),
                label: 'Gap',
              ),
            ),
            ReaderLayoutChoice(
              buttonKey: const ValueKey('reader_paragraph_indent'),
              semanticsLabel: 'Indented first line',
              selected: paragraphStyle == BookParagraphStyle.indent,
              onTap: () => onParagraphStyleChanged(BookParagraphStyle.indent),
              child: const ReaderLayoutLabeledIcon(
                icon: ReaderLayoutSampleGlyph.paragraphIndent(),
                label: 'Indent',
              ),
            ),
          ],
        ),
        ReaderLayoutChoiceGroup(
          label: 'Alignment',
          choices: [
            ReaderLayoutChoice(
              buttonKey: const ValueKey('reader_align_left'),
              semanticsLabel: 'Left aligned',
              selected: textAlign == BookTextAlign.left,
              onTap: () => onTextAlignChanged(BookTextAlign.left),
              child: const ReaderLayoutLabeledIcon(
                icon: Icon(QuarkIcons.format_align_left, size: 20),
                label: 'Left',
              ),
            ),
            ReaderLayoutChoice(
              buttonKey: const ValueKey('reader_align_justify'),
              semanticsLabel: 'Justified',
              selected: textAlign == BookTextAlign.justify,
              onTap: () => onTextAlignChanged(BookTextAlign.justify),
              child: const ReaderLayoutLabeledIcon(
                icon: Icon(QuarkIcons.format_align_justify, size: 20),
                label: 'Justified',
              ),
            ),
          ],
        ),
        if (onHyphenateChanged case final onHyphenate?)
          QuarkReaderHyphenationControl(
            enabled: hyphenate,
            textAlign: textAlign,
            availability: hyphenationAvailability,
            onChanged: onHyphenate,
          ),
        ReaderLayoutChoiceGroup(
          label: 'Letter spacing',
          choices: [
            for (final (step, spacing) in letterSpacings.indexed)
              ReaderLayoutChoice(
                buttonKey: ValueKey('reader_letter_spacing_$step'),
                semanticsLabel:
                    'Letter spacing ${step + 1} of ${letterSpacings.length}',
                selected: step == letterSpacingStep,
                onTap: () => onLetterSpacingChanged(step),
                child: Text(
                  'abc',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    letterSpacing: spacing,
                  ),
                  textScaler: TextScaler.noScaling,
                ),
              ),
          ],
        ),
        ReaderLayoutChoiceGroup(
          label: 'Word spacing',
          choices: [
            for (final (step, spacing) in wordSpacings.indexed)
              ReaderLayoutChoice(
                buttonKey: ValueKey('reader_word_spacing_$step'),
                semanticsLabel:
                    'Word spacing ${step + 1} of ${wordSpacings.length}',
                selected: step == wordSpacingStep,
                onTap: () => onWordSpacingChanged(step),
                child: Text(
                  'a b',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    wordSpacing: spacing,
                  ),
                  textScaler: TextScaler.noScaling,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
