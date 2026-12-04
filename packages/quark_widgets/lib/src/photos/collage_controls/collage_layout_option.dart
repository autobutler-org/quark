import 'package:material_ui/material_ui.dart';

import '../../core/quark_tappable.dart';
import '../../models/collage_layout.dart';
import '../../theme/quark_tokens.dart';

/// One layout in [CollageControls]: a small drawing of its tiles, outlined
/// in the primary color while it is the one picked.
class CollageLayoutOption extends StatelessWidget {
  /// Creates the option for [layout].
  const CollageLayoutOption({
    required this.layout,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The layout drawn.
  final CollageLayout layout;

  /// Whether it is the layout picked now.
  final bool selected;

  /// Picks it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    const size = Size(40, 40);
    final tileColor = selected ? tokens.primary : tokens.mutedForeground;
    return Tooltip(
      message: layout.label,
      child: Semantics(
        button: true,
        selected: selected,
        label: layout.label,
        child: QuarkTappable(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(
                color: selected ? tokens.primary : tokens.border,
                width: selected ? 2 : 1,
              ),
            ),
            child: SizedBox.fromSize(
              size: size,
              child: Stack(
                children: [
                  for (final tile in layout.tiles)
                    Positioned.fromRect(
                      rect: collageTileRect(tile, size, 3),
                      child: ColoredBox(color: tileColor),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
