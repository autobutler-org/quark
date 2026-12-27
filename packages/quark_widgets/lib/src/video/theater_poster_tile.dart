import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/theater_tile_item.dart';
import '../theme/quark_tokens.dart';
import 'theater_progress_bar.dart';
import 'theater_watched_mark.dart';

/// One film or show in the theater: a 2:3 poster, a check on it once it is
/// watched, a bar under it while it is part way through, then the title and
/// an optional second line.
///
/// The poster comes from [posterBuilder]; the caller decides between a
/// poster image and a frame of the video. Without one, and behind it while it
/// loads, the tile shows a film glyph.
///
/// Key prefix: `theater_tile_<id>` on the tappable tile.
///
/// ```dart
/// TheaterPosterTile(
///   item: const TheaterTileItem(id: 'heist', title: 'Heist', subtitle: '2019'),
///   posterBuilder: (context, item) => Image(image: posterFor(item.id), fit: BoxFit.cover),
///   onTap: () => play('heist'),
/// )
/// ```
class TheaterPosterTile extends StatelessWidget {
  /// Creates the tile for [item], opened with [onTap].
  const TheaterPosterTile({
    required this.item,
    required this.onTap,
    this.posterBuilder,
    super.key,
  });

  /// The film or show the tile shows.
  final TheaterTileItem item;

  /// Called when the tile is tapped.
  final VoidCallback onTap;

  /// Builds the poster, filling a 2:3 box. Null shows the film glyph.
  final Widget Function(BuildContext context, TheaterTileItem item)?
  posterBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(tokens.radiusMd);
    final progress = item.watched ? null : item.progress;
    final status = item.watched
        ? 'watched'
        : progress != null
        ? '${(progress * 100).round()}% watched'
        : null;
    return Semantics(
      button: true,
      label: [
        item.title,
        item.subtitle,
        ?status,
      ].where((s) => s.isNotEmpty).join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('theater_tile_${item.id}'),
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingXs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: tokens.spacingXs,
              children: [
                AspectRatio(
                  aspectRatio: 2 / 3,
                  child: ClipRRect(
                    borderRadius: radius,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(
                          color: colorScheme.surfaceContainerHighest,
                          child: Icon(
                            QuarkIcons.movie_outlined,
                            size: 40,
                            color: tokens.mutedForeground,
                          ),
                        ),
                        if (posterBuilder case final build?)
                          build(context, item),
                        if (item.watched)
                          const Positioned(
                            top: 6,
                            right: 6,
                            child: TheaterWatchedMark(),
                          ),
                      ],
                    ),
                  ),
                ),
                if (progress != null) TheaterProgressBar(value: progress),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
                if (item.subtitle.isNotEmpty)
                  Text(
                    item.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: tokens.mutedForeground,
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
