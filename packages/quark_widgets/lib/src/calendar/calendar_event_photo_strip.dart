import 'package:material_ui/material_ui.dart';

import '../models/photo_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_event_photo_strip/event_photo_tile.dart';

/// The photos taken during a calendar event, in its details: a heading, up
/// to [maxPhotos] thumbnails in a row that scrolls sideways, and See all.
///
/// Which photos those are is the caller's, matched by capture time. With no
/// photos the strip draws nothing at all, no heading and no placeholder, so a
/// caller can place it before its photos arrive and it appears when they do.
/// Tapping a thumbnail calls [onOpen]; See all calls [onSeeAll], and shows
/// [total] when more photos were taken than the strip holds.
///
/// Keys: `calendar_event_photos` on the strip, `calendar_event_photo_<id>`
/// on each thumbnail and `calendar_event_photos_see_all` on See all.
///
/// ```dart
/// CalendarEventPhotoStrip(
///   photos: eventPhotos.photos,
///   total: eventPhotos.total,
///   thumbnailBuilder: (context, photo) => Image.network(urlFor(photo)),
///   onOpen: openPhoto,
///   onSeeAll: openSpanInPhotos,
/// )
/// ```
class CalendarEventPhotoStrip extends StatelessWidget {
  /// Creates the strip over [photos].
  const CalendarEventPhotoStrip({
    required this.photos,
    required this.thumbnailBuilder,
    required this.onOpen,
    required this.onSeeAll,
    this.total,
    this.thumbnailSize = 72,
    super.key,
  });

  /// The most the strip shows; the rest are behind See all.
  static const int maxPhotos = 8;

  /// The photos taken during the event, oldest first. Only the first
  /// [maxPhotos] are shown. Empty draws nothing.
  final List<PhotoItem> photos;

  /// How many photos were taken during the event in all, or null when that
  /// is [photos]' length.
  final int? total;

  /// Draws one photo's thumbnail, filling a [thumbnailSize] square.
  final Widget Function(BuildContext context, PhotoItem photo) thumbnailBuilder;

  /// Called with the photo tapped.
  final ValueChanged<PhotoItem> onOpen;

  /// Called by See all.
  final VoidCallback onSeeAll;

  /// The side of each square thumbnail, in logical pixels.
  final double thumbnailSize;

  @override
  Widget build(BuildContext context) {
    if (photos.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final shown = photos.take(maxPhotos).toList();
    final count = total ?? photos.length;
    return Column(
      key: const ValueKey('calendar_event_photos'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: tokens.spacingXs,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Photos from this event',
                style: textTheme.titleSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              key: const ValueKey('calendar_event_photos_see_all'),
              onPressed: onSeeAll,
              child: Text(count > shown.length ? 'See all $count' : 'See all'),
            ),
          ],
        ),
        SizedBox(
          height: thumbnailSize,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: shown.length,
            separatorBuilder: (context, _) => SizedBox(width: tokens.spacingXs),
            itemBuilder: (context, i) => EventPhotoTile(
              key: ValueKey('calendar_event_photo_${shown[i].id}'),
              photo: shown[i],
              size: thumbnailSize,
              thumbnailBuilder: thumbnailBuilder,
              onOpen: onOpen,
            ),
          ),
        ),
      ],
    );
  }
}
