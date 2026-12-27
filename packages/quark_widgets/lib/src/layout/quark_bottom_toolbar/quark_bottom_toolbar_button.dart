import 'package:material_ui/material_ui.dart';

import '../../models/quark_bottom_toolbar_item.dart';
import '../../theme/quark_tokens.dart';

/// One control of a `QuarkBottomToolbar`: [item]'s glyph over its word, at
/// least `QuarkBottomToolbar.minTarget` square, opening the item's menu
/// when it has one.
///
/// Key prefixes: `bottom_toolbar_<id>` on the control.
class QuarkBottomToolbarButton extends StatelessWidget {
  /// Draws [item].
  const QuarkBottomToolbarButton({
    required this.item,
    required this.minTarget,
    super.key,
  });

  /// The control.
  final QuarkBottomToolbarItem item;

  /// The smallest side of the touch target.
  final double minTarget;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final enabled = item.enabled;
    final color = !enabled
        ? tokens.mutedForeground.withValues(alpha: 0.5)
        : item.selected
        ? tokens.primary
        : tokens.foreground;
    return MenuAnchor(
      menuChildren: item.menuChildren,
      builder: (context, menu, _) {
        final VoidCallback? onTap = item.menuChildren.isNotEmpty
            ? () => menu.isOpen ? menu.close() : menu.open()
            : item.onPressed;
        return Semantics(
          button: true,
          enabled: enabled,
          selected: item.selected,
          label: item.tooltip ?? item.label,
          excludeSemantics: true,
          onTap: onTap,
          child: Tooltip(
            message: item.tooltip ?? item.label,
            excludeFromSemantics: true,
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: ValueKey('bottom_toolbar_${item.id}'),
              onTap: onTap,
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: minTarget,
                  minHeight: minTarget,
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.spacingXs,
                    vertical: tokens.spacingXs,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(item.icon, size: 22, color: color),
                      Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(
                          context,
                        ).textTheme.labelSmall?.copyWith(color: color),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
