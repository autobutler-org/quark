import 'package:material_ui/material_ui.dart';

import '../../core/quark_tappable.dart';
import '../../theme/quark_tokens.dart';

/// One border color in [CollageControls]: a round swatch, ringed in the
/// primary color while it is the one picked.
class CollageColorSwatch extends StatelessWidget {
  /// Creates the swatch for [color].
  const CollageColorSwatch({
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The color offered.
  final Color color;

  /// Its name, for the tooltip and a screen reader.
  final String label;

  /// Whether it is the color picked now.
  final bool selected;

  /// Picks it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: QuarkTappable(
          onTap: onTap,
          child: SizedBox.square(
            // A 48dp target around the 32dp swatch.
            dimension: 48,
            child: Center(
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? tokens.primary : tokens.border,
                    width: selected ? 3 : 1,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
