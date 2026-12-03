import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_tappable.dart';
import '../models/photo_item.dart';

/// The chip on a grid tile that stands for a stack of photos (#4184): a
/// burst or a camera's RAW+JPEG pair, folded into one tile showing its pick.
///
/// A folded burst reads as a stack glyph and its [count], `15`; a folded pair
/// reads `RAW`, since there are always two. An open stack, every frame its
/// own tile, reads as a fold glyph and the count, and tapping it folds the
/// stack back up. Given [onTap] the chip is a button a screen reader names
/// ("Stack of 15 photos, expand") and a keyboard reaches; without it, it is
/// only drawn.
///
/// A finger needs more than the chip to land on, so given [onTap] the badge
/// is a target at least [kMinInteractiveDimension] square with the chip in
/// its bottom left corner, [inset] in from it. Place a tappable badge in the
/// tile's very corner; the inset puts the chip where a drawn one sits.
///
/// Like `VideoBadge` its colors are fixed rather than themed: it is drawn on
/// top of a picture, not on a surface, so a scrim and white text are what
/// keep it readable whatever the frame happens to be.
///
/// Emits no `ValueKey`s of its own; `PhotoGridTile` keys it
/// `photo_tile_stack_<id>`.
///
/// ```dart
/// if (item.isStack)
///   Positioned(
///     bottom: 0,
///     left: 0,
///     child: StackBadge(
///       kind: item.stackKind!,
///       count: item.stackCount,
///       expanded: item.stackExpanded,
///       onTap: () => controller.toggleStack(item.id),
///     ),
///   ),
/// ```
class StackBadge extends StatelessWidget {
  /// Creates the badge for a stack of [count] photos of [kind].
  const StackBadge({
    required this.kind,
    required this.count,
    this.expanded = false,
    this.onTap,
    super.key,
  });

  /// What makes the photos one stack, which words a folded badge.
  final PhotoStackKind kind;

  /// How many photos the stack holds.
  final int count;

  /// Whether the stack is open in the grid, every frame its own tile.
  final bool expanded;

  /// Opens a folded stack or folds an open one. Null draws the badge alone.
  final VoidCallback? onTap;

  /// How far a tappable badge's chip sits in from its target's corner: the
  /// gap a drawn badge keeps from the edge of a tile.
  static const double inset = 4;

  /// What a screen reader says for the badge.
  String get semanticLabel {
    final what = kind == PhotoStackKind.raw
        ? 'RAW and JPEG pair'
        : 'Stack of $count photos';
    return expanded ? '$what, collapse' : '$what, expand';
  }

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
      color: Colors.white,
      fontSize: 11,
      fontWeight: FontWeight.w600,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final borderRadius = BorderRadius.circular(3);
    final chip = Container(
      padding: const EdgeInsets.fromLTRB(2, 1, 4, 1),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: borderRadius,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            expanded ? QuarkIcons.unfold_less : QuarkIcons.photo_stack,
            size: 14,
            color: Colors.white,
          ),
          const SizedBox(width: 2),
          Text(
            kind == PhotoStackKind.raw && !expanded ? 'RAW' : '$count',
            style: style,
          ),
        ],
      ),
    );
    final onTap = this.onTap;
    return Semantics(
      container: true,
      button: onTap != null,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: onTap,
      child: onTap == null
          ? chip
          : QuarkTappable(
              onTap: onTap,
              borderRadius: borderRadius,
              child: Tooltip(
                message: expanded ? 'Collapse stack' : 'Expand stack',
                // A 48dp target around the chip, which is as small as a
                // photo's corner can spare (#2605).
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: kMinInteractiveDimension,
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Padding(
                      padding: const EdgeInsets.all(inset),
                      child: chip,
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
