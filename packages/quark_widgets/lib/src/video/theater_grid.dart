import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../models/theater_tile_item.dart';
import '../theme/quark_tokens.dart';
import '../core/quark_loader.dart';
import 'theater_poster_tile.dart';

/// The theater's shelf: one `TheaterPosterTile` per film or show, as many
/// across as fit, under an optional [header] that scrolls with them, such as
/// a `ContinueWatchingRow`.
///
/// It renders what it is given: a loader while [isLoading], [error] when
/// set, [emptyHeadline] and [emptySubtext] when [items] is empty, otherwise
/// the tiles. Every state scrolls, so a pull to refresh works on all of them.
///
/// Key prefixes: `theater_grid` on the scroll view, and the tiles'
/// `theater_tile_<id>`.
///
/// ```dart
/// TheaterGrid(
///   items: films,
///   emptyHeadline: 'No films yet',
///   emptySubtext: 'Put videos in a folder named Movies.',
///   posterBuilder: (context, item) => posterFor(item),
///   onOpen: (item) => play(item.id),
/// )
/// ```
class TheaterGrid extends StatelessWidget {
  /// Creates the shelf of [items], opening one with [onOpen].
  const TheaterGrid({
    required this.items,
    required this.onOpen,
    required this.emptyHeadline,
    this.emptySubtext,
    this.isLoading = false,
    this.error,
    this.header,
    this.posterBuilder,
    super.key,
  });

  /// The films or shows, in the order to show them.
  final List<TheaterTileItem> items;

  /// Called with the item whose tile was tapped.
  final ValueChanged<TheaterTileItem> onOpen;

  /// The empty state's headline.
  final String emptyHeadline;

  /// The empty state's second line; null for none.
  final String? emptySubtext;

  /// Whether the first listing is on its way, with nothing to show yet.
  final bool isLoading;

  /// The sentence to show instead of the tiles; null when there is none.
  final String? error;

  /// Shown above the tiles in every state but loading; null for none.
  final Widget? header;

  /// Builds a tile's poster; see `TheaterPosterTile.posterBuilder`.
  final Widget Function(BuildContext context, TheaterTileItem item)?
  posterBuilder;

  @override
  Widget build(BuildContext context) {
    if (isLoading) return const Center(child: QuarkLoader());
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final Widget body;
    if (error != null) {
      body = SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: Text(
              error,
              textAlign: TextAlign.center,
              style: TextStyle(color: tokens.error),
            ),
          ),
        ),
      );
    } else if (items.isEmpty) {
      body = SliverFillRemaining(
        hasScrollBody: false,
        child: EmptyStateWidget(
          icon: QuarkIcons.movie_outlined,
          headline: emptyHeadline,
          subtext: emptySubtext,
        ),
      );
    } else {
      body = SliverPadding(
        padding: EdgeInsets.all(tokens.spacingSm),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 180,
            crossAxisSpacing: tokens.spacingSm,
            mainAxisSpacing: tokens.spacingSm,
            // A 2:3 poster and three lines of text under it.
            childAspectRatio: 0.5,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) => TheaterPosterTile(
            item: items[i],
            posterBuilder: posterBuilder,
            onTap: () => onOpen(items[i]),
          ),
        ),
      );
    }
    return CustomScrollView(
      key: const ValueKey('theater_grid'),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        if (header case final header?) SliverToBoxAdapter(child: header),
        body,
      ],
    );
  }
}
