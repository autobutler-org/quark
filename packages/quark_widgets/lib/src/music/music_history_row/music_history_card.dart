import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../music_cover_art.dart';
import '../music_history_item.dart';

/// One card in a [MusicHistoryRow]: cover art, title, artist (or album), and
/// optionally the play count.
///
/// Keyed `<keyPrefix>_<item.id>` on the tappable surface.
class MusicHistoryCard extends StatelessWidget {
  /// Creates a history card for [item], keyed under [keyPrefix].
  const MusicHistoryCard({
    required this.item,
    required this.keyPrefix,
    required this.onTap,
    this.coverBuilder,
    this.showPlayCount = false,
    super.key,
  });

  /// The track and play count to render.
  final MusicHistoryItem item;

  /// Key prefix combined with `<item.id>` for the card's `InkWell`.
  final String keyPrefix;

  /// Called when the card is tapped.
  final VoidCallback onTap;

  /// Builds the track's cover art. Null shows [MusicCoverArt]'s placeholder.
  final WidgetBuilder? coverBuilder;

  /// Whether to render the play count line below the subtitle.
  final bool showPlayCount;

  /// Width of each card in the horizontal strip.
  static const double width = 220;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final track = item.track;
    final subtitle = track.artist.isNotEmpty ? track.artist : track.album;
    final countLabel =
        '${item.playCount} ${item.playCount == 1 ? 'play' : 'plays'}';
    final semanticsParts = [
      track.title,
      if (subtitle.isNotEmpty) subtitle,
      if (showPlayCount) countLabel,
    ];

    return SizedBox(
      width: width,
      child: Semantics(
        button: true,
        label: semanticsParts.join(', '),
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          color: colorScheme.surfaceContainerHighest,
          shape: RoundedRectangleBorder(
            side: BorderSide(color: colorScheme.outline),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: ValueKey('${keyPrefix}_${item.id}'),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingSm),
                child: Row(
                  spacing: tokens.spacingSm,
                  children: [
                    SizedBox.square(
                      dimension: 48,
                      child: MusicCoverArt(
                        semanticLabel: 'Cover for ${track.title}',
                        coverBuilder: coverBuilder,
                      ),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          if (subtitle.isNotEmpty)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: tokens.mutedForeground,
                              ),
                            ),
                          if (showPlayCount)
                            Text(
                              countLabel,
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
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
