import 'package:material_ui/material_ui.dart';

import '../../core/quark_tappable.dart';
import '../../models/photo_item.dart';
import '../../theme/quark_tokens.dart';
import '../photo_timeline/photo_count_label.dart';

/// One year in a `PhotoYearsView`: a cover photo filling the tile, the year
/// over it in large type and its photo count under that.
///
/// The text sits on a dark scrim over the photo, in white, whatever the
/// theme: like `PhotoGridTile`'s badges, it is read against a picture, not a
/// surface. With no cover on hand the tile is a plain card.
///
/// Key: `photo_year_<year>`, set by the view.
///
/// ```dart
/// PhotoYearTile(
///   year: 2025,
///   count: 1204,
///   cover: photos.first,
///   thumbnailBuilder: buildThumbnail,
///   onTap: () => zoomInto(2025),
/// );
/// ```
class PhotoYearTile extends StatelessWidget {
  /// Creates the tile for [year].
  const PhotoYearTile({
    required this.year,
    required this.count,
    required this.cover,
    required this.thumbnailBuilder,
    required this.onTap,
    super.key,
  });

  /// The calendar year.
  final int year;

  /// How many photos the year holds.
  final int count;

  /// The photo the tile shows, or null for a plain card.
  final PhotoItem? cover;

  /// Builds [cover]'s thumbnail.
  final Widget Function(BuildContext context, PhotoItem item) thumbnailBuilder;

  /// Called when the tile is tapped, or activated from the keyboard.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusMd);
    final cover = this.cover;
    final countText = photoCountLabel(count);
    return Semantics(
      button: true,
      label: '$year, $countText',
      child: QuarkTappable(
        onTap: onTap,
        borderRadius: radius,
        child: ExcludeSemantics(
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (cover == null)
                  ColoredBox(color: tokens.card)
                else
                  thumbnailBuilder(context, cover),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black54],
                      stops: [0.45, 1],
                    ),
                  ),
                ),
                Positioned(
                  left: tokens.spacingSm + tokens.spacingXs,
                  right: tokens.spacingSm,
                  bottom: tokens.spacingSm + tokens.spacingXs,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '$year',
                        maxLines: 1,
                        overflow: TextOverflow.fade,
                        softWrap: false,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          shadows: [
                            Shadow(blurRadius: 4, color: Colors.black54),
                          ],
                        ),
                      ),
                      Text(
                        countText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                          shadows: [
                            Shadow(blurRadius: 4, color: Colors.black54),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
