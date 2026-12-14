import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/theater_episode_item.dart';
import '../models/theater_season_item.dart';
import '../theme/quark_tokens.dart';
import 'theater_season_list/theater_episode_row.dart';

/// A show's seasons in the theater, each under a heading that says how many
/// of its episodes are watched, its episodes in order below it.
///
/// It renders what it is given: a loader while [isLoading], [error] when
/// set, an empty state when [seasons] is empty, otherwise the episodes. Every
/// state scrolls, so a pull to refresh works on all of them.
///
/// Key prefixes: `theater_season_<number>` on each heading and
/// `theater_episode_<id>` on each episode.
///
/// ```dart
/// TheaterSeasonList(
///   seasons: [
///     TheaterSeasonItem(number: 1, episodes: [
///       TheaterEpisodeItem(id: 's1e1', name: 'Show S01E01.mkv', number: 1, title: 'Pilot'),
///     ]),
///   ],
///   onOpen: (episode) => play(episode.id),
/// )
/// ```
class TheaterSeasonList extends StatelessWidget {
  /// Creates the list of [seasons], opening an episode with [onOpen].
  const TheaterSeasonList({
    required this.seasons,
    required this.onOpen,
    this.isLoading = false,
    this.error,
    this.thumbnailBuilder,
    super.key,
  });

  /// The seasons, in the order to show them.
  final List<TheaterSeasonItem> seasons;

  /// Called with the episode tapped.
  final ValueChanged<TheaterEpisodeItem> onOpen;

  /// Whether the show is on its way, with nothing to show yet.
  final bool isLoading;

  /// The sentence to show instead of the episodes; null when there is none.
  final String? error;

  /// Builds an episode's frame, filling a 16:9 box. Null shows the film glyph.
  final Widget Function(BuildContext context, TheaterEpisodeItem episode)?
  thumbnailBuilder;

  @override
  Widget build(BuildContext context) {
    if (isLoading) return const Center(child: QuarkLoader());
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    if (error != null || seasons.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: error != null
                ? Center(
                    child: Padding(
                      padding: EdgeInsets.all(tokens.spacingLg),
                      child: Text(
                        error,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: tokens.error),
                      ),
                    ),
                  )
                : const EmptyStateWidget(
                    icon: QuarkIcons.movie_outlined,
                    headline: 'No episodes here',
                    subtext: 'This show has no videos left in its folder.',
                  ),
          ),
        ],
      );
    }
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        for (final season in seasons) ...[
          SliverToBoxAdapter(
            child: Semantics(
              header: true,
              child: Padding(
                key: ValueKey('theater_season_${season.number}'),
                padding: EdgeInsets.fromLTRB(
                  tokens.spacingMd,
                  tokens.spacingMd,
                  tokens.spacingMd,
                  tokens.spacingXs,
                ),
                child: Wrap(
                  spacing: tokens.spacingSm,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    Text(
                      season.title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '${season.watchedCount} of ${season.episodes.length} watched',
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SliverList.builder(
            itemCount: season.episodes.length,
            itemBuilder: (context, i) => TheaterEpisodeRow(
              episode: season.episodes[i],
              thumbnailBuilder: thumbnailBuilder,
              onTap: () => onOpen(season.episodes[i]),
            ),
          ),
        ],
      ],
    );
  }
}
