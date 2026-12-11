import 'package:material_ui/material_ui.dart';

import '../albums/album_sidebar/album_sidebar_view_tile.dart';
import '../models/photo_media_type.dart';
import '../theme/quark_tokens.dart';

/// The "Media types" section of a photo sidebar (#4178): a row for each kind
/// of media the library holds, Videos, Live Photos, Screenshots, RAW,
/// Panoramas, Selfies and Slow motion, each with its count. A kind with
/// nothing in it has no row, and with no row at all the section draws
/// nothing, heading included.
///
/// Built to sit in a `PhotoLibrarySidebar`'s `mediaTypes` slot, so it is on
/// screen wherever the albums are: the wide sidebar and a phone's library
/// sheet. Its rows are drawn like the sidebar's "All photos" and "Recently
/// added" rows. The counts and the selected kind are the caller's; a tap goes
/// out through [onSelected].
///
/// [isPending] adds a "Still sorting some photos" line under the heading
/// while the Quark has not read every file's headers, so a count that is
/// still growing does not read as final.
///
/// Key prefixes: `photo_media_type_<PhotoMediaType.id>` on each row,
/// `photo_media_type_pending` on the pending line.
///
/// ```dart
/// PhotoMediaTypeList(
///   counts: {PhotoMediaType.videos: 12, PhotoMediaType.screenshots: 40},
///   selected: controller.mediaType,
///   isPending: controller.mediaTypesPending,
///   onSelected: controller.showMediaType,
/// );
/// ```
class PhotoMediaTypeList extends StatelessWidget {
  /// Creates the section over [counts].
  const PhotoMediaTypeList({
    required this.counts,
    required this.onSelected,
    this.selected,
    this.isPending = false,
    super.key,
  });

  /// How many photos or videos each kind holds. A kind missing or at zero
  /// has no row.
  final Map<PhotoMediaType, int> counts;

  /// The kind showing, highlighted, or null for none.
  final PhotoMediaType? selected;

  /// Whether some files have not been sorted into kinds yet.
  final bool isPending;

  /// Called with the kind whose row was tapped.
  final ValueChanged<PhotoMediaType> onSelected;

  @override
  Widget build(BuildContext context) {
    final types = [
      for (final type in PhotoMediaType.values)
        if ((counts[type] ?? 0) > 0) type,
    ];
    if (types.isEmpty) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    final tokens = QuarkTokens.of(context);
    final muted = colorScheme.onSurface.withValues(alpha: 0.5);
    final inset = tokens.spacingSm + tokens.spacingXs;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: inset,
            vertical: tokens.spacingXs,
          ),
          child: Text(
            'Media types',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: muted,
              letterSpacing: 0.8,
            ),
          ),
        ),
        if (isPending)
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 0, inset, tokens.spacingXs),
            child: Text(
              'Still sorting some photos',
              key: const ValueKey('photo_media_type_pending'),
              style: TextStyle(fontSize: 12, color: tokens.mutedForeground),
            ),
          ),
        for (final type in types)
          AlbumSidebarViewTile(
            rowKey: ValueKey('photo_media_type_${type.id}'),
            icon: type.icon,
            label: type.label,
            count: counts[type],
            isSelected: type == selected,
            onTap: () => onSelected(type),
          ),
      ],
    );
  }
}
