import 'package:material_ui/material_ui.dart';

import '../models/quark_bottom_toolbar_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_bottom_toolbar/quark_bottom_toolbar_button.dart';

/// A phone editor's toolbar along the bottom of the screen, within reach of
/// a thumb: a few [items], each a glyph over a short word, sharing the width
/// evenly.
///
/// Every control is at least [minTarget] square, so none is too small to
/// hit. An item with `menuChildren` opens its menu above the bar; one
/// without calls its `onPressed`, and one with neither is drawn disabled. A
/// `selected` item, such as an armed drawing tool, is drawn in the primary
/// color.
///
/// The bar keeps clear of the system gesture area at the bottom of the
/// screen.
///
/// Key prefixes: `bottom_toolbar` on the bar, `bottom_toolbar_<id>` on each
/// item.
///
/// ```dart
/// QuarkBottomToolbar(
///   items: [
///     QuarkBottomToolbarItem(
///       id: 'text',
///       icon: QuarkIcons.text_box,
///       label: 'Text',
///       onPressed: armTextTool,
///     ),
///     QuarkBottomToolbarItem(
///       id: 'undo',
///       icon: QuarkIcons.undo,
///       label: 'Undo',
///       onPressed: canUndo ? undo : null,
///     ),
///   ],
/// );
/// ```
class QuarkBottomToolbar extends StatelessWidget {
  /// Creates the bar holding [items].
  const QuarkBottomToolbar({required this.items, super.key});

  /// The controls, in order from the start edge.
  final List<QuarkBottomToolbarItem> items;

  /// The smallest side of any control's touch target: Android's 48, which
  /// clears iOS's 44 too.
  static const double minTarget = kMinInteractiveDimension;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return DecoratedBox(
      key: const ValueKey('bottom_toolbar'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingXs),
          child: Row(
            children: [
              for (final item in items)
                Expanded(
                  child: QuarkBottomToolbarButton(
                    item: item,
                    minTarget: minTarget,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
