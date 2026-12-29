import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// What follows the pointer while photos are carried out of a `PhotoGrid`:
/// the photo picked up, and for more than one a small stack with how many.
///
/// Key prefix: `photo_carry_count` on the number.
class PhotoCarryStack extends StatelessWidget {
  /// Creates the picture of [count] photos led by [child].
  const PhotoCarryStack({
    required this.size,
    required this.count,
    required this.child,
    super.key,
  });

  /// The longest a side gets, so a big tile does not hide the albums it is
  /// carried to.
  static const double maxExtent = 96;

  /// The size drawn for a tile of [tile]: the same shape, no longer than
  /// [maxExtent].
  static Size sizeFor(Size tile) =>
      tile * math.min(1, maxExtent / math.max(1, tile.longestSide));

  /// The size of the photo on top.
  final Size size;

  /// How many photos are carried.
  final int count;

  /// The photo picked up, usually its thumbnail.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusSm);
    return SizedBox.fromSize(
      size: size,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          if (count > 1)
            for (final turn in [if (count > 2) -0.12, 0.08])
              Transform.rotate(
                angle: turn,
                child: Material(
                  elevation: 3,
                  color: tokens.card,
                  shape: RoundedRectangleBorder(
                    borderRadius: radius,
                    side: BorderSide(color: tokens.border),
                  ),
                ),
              ),
          Material(
            elevation: 6,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
          if (count > 1)
            Positioned(
              top: -tokens.spacingSm,
              right: -tokens.spacingSm,
              child: Material(
                color: tokens.primary,
                shape: const StadiumBorder(),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.spacingSm,
                    vertical: tokens.spacingXs / 2,
                  ),
                  child: Text(
                    '$count',
                    key: const ValueKey('photo_carry_count'),
                    style: TextStyle(
                      color: tokens.primaryForeground,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
