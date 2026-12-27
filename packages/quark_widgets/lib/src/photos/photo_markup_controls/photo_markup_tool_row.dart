import 'package:material_ui/material_ui.dart';

import '../../layout/quark_toolbar_scroller.dart';
import '../../models/photo_markup.dart';
import '../../theme/quark_tokens.dart';

/// The tools of [PhotoMarkupControls]: one chip per [PhotoMarkupTool] on a
/// single line that scrolls sideways when the screen is narrower than the
/// chips (#5492).
///
/// The row never wraps, so the controls under it keep their place whatever
/// the width. With a mouse, [QuarkToolbarScroller] adds arrows at an edge
/// that has more to show.
///
/// Key prefixes: `photo_markup_tool_<name>` on each chip, named as
/// [PhotoMarkupTool].
class PhotoMarkupToolRow extends StatelessWidget {
  /// Creates the row.
  const PhotoMarkupToolRow({
    required this.tool,
    required this.onChanged,
    super.key,
  });

  /// The tool picked.
  final PhotoMarkupTool tool;

  /// Called with the tool tapped.
  final ValueChanged<PhotoMarkupTool> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return QuarkToolbarScroller(
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          for (final t in PhotoMarkupTool.values)
            ChoiceChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: ValueKey('photo_markup_tool_${t.name}'),
              label: Text(t.label),
              selected: t == tool,
              showCheckmark: false,
              onSelected: (_) => onChanged(t),
            ),
        ],
      ),
    );
  }
}
