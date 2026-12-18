import 'package:material_ui/material_ui.dart';

import '../models/book_font.dart';
import '../theme/quark_tokens.dart';
import 'quark_reader_font_control/reader_font_label.dart';

/// The font control in a book reader's "Text and page" panel (#4854): a
/// "Font" heading over one large button per font, each showing the font's
/// name drawn in that font and a few plain words on what it is for. The
/// chosen one is filled and carries a check.
///
/// It holds no font of its own and loads none. [selected] is the caller's
/// choice, tapping a button calls [onChanged] with its font, and the caller
/// loads the fonts' regular faces (`BookFonts.load(font, regularOnly:
/// true)`) so each name can be drawn in its face; until then a name falls
/// back to another font.
///
/// Key prefix: `reader_font_<name>` on each button, where `<name>` is the
/// [BookFont]'s enum name, for example `reader_font_literata`.
///
/// ```dart
/// QuarkReaderFontControl(
///   fonts: ReaderConfig.fonts,
///   selected: settings.font,
///   onChanged: controller.setFont,
/// );
/// ```
class QuarkReaderFontControl extends StatelessWidget {
  /// Creates the control with [selected] of [fonts] chosen.
  const QuarkReaderFontControl({
    required this.fonts,
    required this.selected,
    required this.onChanged,
    this.label = 'Font',
    super.key,
  });

  /// The smallest height of every button, larger than the 48dp minimum.
  static const double buttonHeight = 64;

  /// The fonts to choose from, in the order shown.
  final List<BookFont> fonts;

  /// The chosen font.
  final BookFont selected;

  /// Called with the font tapped.
  final ValueChanged<BookFont> onChanged;

  /// The heading over the buttons.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(buttonHeight)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
      ),
      alignment: AlignmentDirectional.centerStart,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        Semantics(
          header: true,
          child: Text(
            label,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        for (final font in fonts)
          Semantics(
            selected: font == selected,
            label: '${font.label}. ${font.description}',
            excludeSemantics: true,
            button: true,
            onTap: () => onChanged(font),
            child: font == selected
                ? FilledButton(
                    key: ValueKey('reader_font_${font.name}'),
                    style: style,
                    onPressed: () => onChanged(font),
                    child: ReaderFontLabel(font: font, chosen: true),
                  )
                : OutlinedButton(
                    key: ValueKey('reader_font_${font.name}'),
                    style: style,
                    onPressed: () => onChanged(font),
                    child: ReaderFontLabel(font: font, chosen: false),
                  ),
          ),
      ],
    );
  }
}
