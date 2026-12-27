import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_highlight_color.dart';
import '../models/book_selection_action.dart';
import '../theme/quark_contrast.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_selection_menu/book_selection_menu_button.dart';
import 'quark_book_selection_menu/book_selection_menu_layout.dart';

/// A compact floating menu opened when a reader taps an existing highlight in
/// `QuarkBookView` (#4870).
///
/// Offers the four highlight colors (`yellow`, `green`, `blue`, `pink`) above
/// **Note**, **Copy**, and **Remove**. Colors come from the active reader
/// palette (or [palette] when passed directly), and positioning reuses
/// [BookSelectionMenuLayoutDelegate] so the menu stays inside narrow (`360` dp)
/// and wide viewports alike without covering the passage.
///
/// Key prefixes: `book_highlight_menu` on the menu surface,
/// `book_highlight_color_<name>` on each color swatch, and
/// `book_highlight_action_note`, `book_highlight_action_copy`, and
/// `book_highlight_action_remove` on the action buttons.
///
/// ```dart
/// QuarkBookHighlightMenu(
///   selectedColor: BookHighlightColor.yellow,
///   anchorRect: highlightBounds,
///   onColorSelected: (color) => recolor(highlight, color),
///   onNote: () => editNote(highlight),
///   onCopy: () => copyPassage(highlight),
///   onRemove: () => remove(highlight),
/// );
/// ```
class QuarkBookHighlightMenu extends StatelessWidget {
  /// Creates a highlight edit menu anchored beside [anchorRect], or inline when
  /// [anchorRect] is null.
  const QuarkBookHighlightMenu({
    required this.selectedColor,
    required this.onColorSelected,
    required this.onNote,
    required this.onCopy,
    required this.onRemove,
    this.hasNote = false,
    this.anchorRect,
    this.palette,
    super.key,
  });

  /// The highlight's current color, marked with a check on its swatch.
  final BookHighlightColor selectedColor;

  /// Called when the reader taps one of the four color swatches.
  final ValueChanged<BookHighlightColor> onColorSelected;

  /// Called when the reader taps **Note**.
  final VoidCallback onNote;

  /// Called when the reader taps **Copy**.
  final VoidCallback onCopy;

  /// Called when the reader taps **Remove**.
  final VoidCallback onRemove;

  /// Whether the highlight already carries a note.
  final bool hasNote;

  /// Bounding box of the tapped highlight in the parent's coordinates. When
  /// non-null, the menu anchors above or below it inside the viewport; when
  /// null, the menu card renders inline.
  final Rect? anchorRect;

  /// Optional reader palette override; when null, colors come from the active
  /// theme's `QuarkTokens` and `QuarkReaderHighlightColors`.
  final QuarkReaderPalette? palette;

  @override
  Widget build(BuildContext context) {
    final themeTokens = QuarkTokens.of(context);
    final tokens = palette?.tokensOver(themeTokens) ?? themeTokens;
    final highlights =
        palette?.highlights ?? QuarkReaderPalette.highlightsOf(context);
    final radius = BorderRadius.circular(tokens.radiusMd);

    final actions = [
      BookSelectionAction(
        id: 'note',
        label: 'Note',
        icon: hasNote ? QuarkIcons.reader_note_filled : QuarkIcons.reader_note,
        onPressed: onNote,
      ),
      BookSelectionAction(
        id: 'copy',
        label: 'Copy',
        icon: QuarkIcons.content_copy,
        onPressed: onCopy,
      ),
      BookSelectionAction(
        id: 'remove',
        label: 'Remove',
        icon: QuarkIcons.delete_outline,
        onPressed: onRemove,
      ),
    ];

    final surface = Semantics(
      container: true,
      label: 'Highlight actions',
      child: Material(
        key: const ValueKey('book_highlight_menu'),
        color: tokens.card,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: tokens.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingXs),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Wrap(
                spacing: tokens.spacingXs,
                runSpacing: tokens.spacingXs,
                alignment: WrapAlignment.center,
                children: [
                  for (final color in BookHighlightColor.values)
                    _HighlightColorSwatch(
                      color: color,
                      fill: Color.alphaBlend(
                        highlights[color.index],
                        tokens.background,
                      ),
                      selected: color == selectedColor,
                      tokens: tokens,
                      onTap: () => onColorSelected(color),
                    ),
                ],
              ),
              SizedBox(height: tokens.spacingXs),
              Wrap(
                spacing: tokens.spacingXs,
                runSpacing: tokens.spacingXs,
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final action in actions)
                    BookSelectionMenuButton(
                      action: action,
                      tokens: tokens,
                      keyPrefix: 'book_highlight_action_',
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    final rect = anchorRect;
    if (rect == null) return surface;

    return CustomSingleChildLayout(
      delegate: BookSelectionMenuLayoutDelegate(
        selectionRect: rect,
        margin: tokens.spacingSm,
        gap: tokens.spacingSm,
        handleClearance: 0,
      ),
      child: surface,
    );
  }
}

class _HighlightColorSwatch extends StatelessWidget {
  const _HighlightColorSwatch({
    required this.color,
    required this.fill,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final BookHighlightColor color;
  final Color fill;
  final bool selected;
  final QuarkTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final checkColor = moreLegibleOn(
      fill,
      tokens.foreground,
      tokens.background,
    );
    return Tooltip(
      message: color.label,
      child: Semantics(
        button: true,
        selected: selected,
        label: '${color.label} highlight',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: ValueKey('book_highlight_color_${color.name}'),
            onTap: onTap,
            customBorder: const CircleBorder(),
            focusColor: tokens.focus.withValues(alpha: 0.16),
            child: SizedBox(
              width: 48,
              height: 48,
              child: Center(
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: fill,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? tokens.foreground : tokens.outline,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: selected
                      ? Icon(QuarkIcons.check, size: 16, color: checkColor)
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
