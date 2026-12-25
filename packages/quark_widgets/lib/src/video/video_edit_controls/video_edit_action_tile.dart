import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One action in a [VideoEditControls] panel: an icon over a short label in
/// an outlined tile (#4210).
///
/// Tiles sit in a row of equal shares, so every action is the same size and
/// lines up with its neighbors. A null [selected] makes a plain action, such
/// as a quarter turn. A non-null [selected] makes a toggle, such as a flip,
/// that fills in while it is on.
///
/// Key: the caller's [key] lands on the tile, which is the tap target.
///
/// ```dart
/// VideoEditActionTile(
///   key: const ValueKey('video_edit_flip_h'),
///   icon: QuarkIcons.flip,
///   label: 'Flip sideways',
///   selected: edits.flipHorizontal,
///   onPressed: onToggleFlipHorizontal,
/// );
/// ```
class VideoEditActionTile extends StatelessWidget {
  /// Creates the tile.
  const VideoEditActionTile({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.iconQuarterTurns = 0,
    this.selected,
    super.key,
  });

  /// Glyph shown above the label.
  final IconData icon;

  /// Clockwise quarter turns applied to [icon], for a glyph that only ships
  /// in one direction.
  final int iconQuarterTurns;

  /// Plain-language name of the action, wrapped onto at most two lines.
  final String label;

  /// Whether a toggle is on. Null for an action that is not a toggle.
  final bool? selected;

  /// Runs the action.
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final on = selected ?? false;
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: on ? tokens.primary : tokens.foreground,
          backgroundColor: on ? tokens.primary.withValues(alpha: 0.12) : null,
          side: BorderSide(color: on ? tokens.primary : tokens.border),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingXs,
            vertical: tokens.spacingSm,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            RotatedBox(
              quarterTurns: iconQuarterTurns,
              child: Icon(icon, size: 22),
            ),
            SizedBox(height: tokens.spacingXs),
            Text(
              label,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
      ),
    );
  }
}
