import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/theater_episode_item.dart';
import '../../theme/quark_tokens.dart';
import '../theater_progress_bar.dart';
import '../theater_watched_mark.dart';

/// One episode in a `TheaterSeasonList`: a 16:9 frame, its number and title,
/// a bar while it is part way through, and a check once it is watched.
///
/// Key prefix: `theater_episode_<id>`.
class TheaterEpisodeRow extends StatelessWidget {
  /// Creates the row for [episode], opened with [onTap].
  const TheaterEpisodeRow({
    required this.episode,
    required this.onTap,
    this.thumbnailBuilder,
    super.key,
  });

  /// The episode the row shows.
  final TheaterEpisodeItem episode;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  /// Builds the frame, filling a 16:9 box. Null shows the film glyph.
  final Widget Function(BuildContext context, TheaterEpisodeItem episode)?
  thumbnailBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final progress = episode.watched ? null : episode.progress;
    return InkWell(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey('theater_episode_${episode.id}'),
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        child: Row(
          spacing: tokens.spacingMd,
          children: [
            SizedBox(
              width: 112,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color: colorScheme.surfaceContainerHighest,
                        child: Icon(
                          QuarkIcons.movie_outlined,
                          size: 24,
                          color: tokens.mutedForeground,
                        ),
                      ),
                      if (thumbnailBuilder case final build?)
                        build(context, episode),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: tokens.spacingXs,
                children: [
                  Text(
                    episode.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  if (progress != null) TheaterProgressBar(value: progress),
                ],
              ),
            ),
            if (episode.watched) const TheaterWatchedMark(),
          ],
        ),
      ),
    );
  }
}
