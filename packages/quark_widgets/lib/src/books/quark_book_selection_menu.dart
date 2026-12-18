import 'package:material_ui/material_ui.dart';

import '../models/book_selection_action.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_selection_menu/book_selection_menu_button.dart';
import 'quark_book_selection_menu/book_selection_menu_layout.dart';

/// A floating menu of actions shown beside selected text in a `QuarkBookView`.
///
/// Takes its entries as [actions] so each reader feature (Copy, Search the web,
/// Share, and later Highlight, Note, Look up, and Search in book) adds an
/// entry without changing the menu. Colors, border, radius, and spacing come
/// from `QuarkTokens` through the active reader theme — or from [palette] when
/// passed directly — so the menu matches white, sepia, dark, black, and custom
/// pages alike.
///
/// When [selectionRect] is given, the menu positions itself inside its parent
/// above or below the selection (and clear of its drag handles) so it stays
/// inside narrow and wide viewports alike and never covers the selected text.
/// When [selectionRect] is null, the menu card renders directly at its natural
/// size. With no [actions], nothing is drawn.
///
/// Key prefixes: `book_selection_menu` on the menu surface and
/// `book_selection_action_<id>` on each action button.
///
/// ```dart
/// QuarkBookSelectionMenu(
///   selectionRect: selectionBounds,
///   actions: [
///     BookSelectionAction(
///       id: 'copy',
///       label: 'Copy',
///       icon: QuarkIcons.content_copy,
///       onPressed: copySelection,
///     ),
///     BookSelectionAction(
///       id: 'search_web',
///       label: 'Search the web',
///       icon: QuarkIcons.search,
///       onPressed: searchSelection,
///     ),
///   ],
/// );
/// ```
class QuarkBookSelectionMenu extends StatelessWidget {
  /// Creates a floating menu for [actions], optionally anchored beside
  /// [selectionRect].
  const QuarkBookSelectionMenu({
    required this.actions,
    this.selectionRect,
    this.handleClearance = 20,
    this.palette,
    super.key,
  });

  /// The ordered list of actions to offer. An empty list draws nothing.
  final List<BookSelectionAction> actions;

  /// Bounding box of the selected text in the parent's coordinate space. When
  /// non-null, the menu positions itself inside the parent without overlapping
  /// this rectangle; when null, the menu card renders inline.
  final Rect? selectionRect;

  /// Vertical space reserved below [selectionRect] for drag handles when the
  /// menu flips underneath the selection.
  final double handleClearance;

  /// Optional reader palette override; when null, colors come from the active
  /// theme's `QuarkTokens` (which `QuarkReaderPalette.themeOver` already sets).
  final QuarkReaderPalette? palette;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    final themeTokens = QuarkTokens.of(context);
    final tokens = palette?.tokensOver(themeTokens) ?? themeTokens;
    final radius = BorderRadius.circular(tokens.radiusMd);

    final surface = Semantics(
      container: true,
      label: 'Selection actions',
      child: Material(
        key: const ValueKey('book_selection_menu'),
        color: tokens.card,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: tokens.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingXs),
          child: Wrap(
            spacing: tokens.spacingXs,
            runSpacing: tokens.spacingXs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final action in actions)
                BookSelectionMenuButton(action: action, tokens: tokens),
            ],
          ),
        ),
      ),
    );

    final rect = selectionRect;
    if (rect == null) return surface;

    return CustomSingleChildLayout(
      delegate: BookSelectionMenuLayoutDelegate(
        selectionRect: rect,
        margin: tokens.spacingSm,
        gap: tokens.spacingSm,
        handleClearance: handleClearance,
      ),
      child: surface,
    );
  }
}
