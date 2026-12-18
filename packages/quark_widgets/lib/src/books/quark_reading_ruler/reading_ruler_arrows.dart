import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The up and down step buttons parked at the outer edge of `QuarkReadingRuler`
/// so a reader can nudge the band one line at a time without dragging.
///
/// Each button holds a full 48x48dp touch target, carries a clear tooltip, and
/// disables itself when its callback is null.
///
/// Keys: `reading_ruler_up` and `reading_ruler_down`.
class ReadingRulerArrows extends StatelessWidget {
  /// Creates the pair of step buttons.
  const ReadingRulerArrows({
    required this.onStepUp,
    required this.onStepDown,
    super.key,
  });

  /// Total height of the stacked up and down 48dp buttons plus divider.
  static const double totalHeight = 97;

  /// Width of the pill holding the two buttons.
  static const double pillWidth = 48;

  /// Called when the up arrow is tapped; null disables the button.
  final VoidCallback? onStepUp;

  /// Called when the down arrow is tapped; null disables the button.
  final VoidCallback? onStepDown;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.outline),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: const ValueKey('reading_ruler_up'),
              icon: const Icon(QuarkIcons.arrow_upward_rounded, size: 20),
              tooltip: 'Move reading ruler up',
              onPressed: onStepUp,
              constraints: const BoxConstraints(
                minWidth: pillWidth,
                minHeight: 48,
              ),
              padding: EdgeInsets.zero,
            ),
            SizedBox(
              width: pillWidth - tokens.spacingMd,
              child: Divider(height: 1, thickness: 1, color: tokens.border),
            ),
            IconButton(
              key: const ValueKey('reading_ruler_down'),
              icon: const Icon(QuarkIcons.arrow_downward_rounded, size: 20),
              tooltip: 'Move reading ruler down',
              onPressed: onStepDown,
              constraints: const BoxConstraints(
                minWidth: pillWidth,
                minHeight: 48,
              ),
              padding: EdgeInsets.zero,
            ),
          ],
        ),
      ),
    );
  }
}
