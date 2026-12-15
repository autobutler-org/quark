import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_menu_label.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';
import 'music_track_item.dart';

/// One song row with cover art, tag metadata, and playback duration.
///
/// The tile draws only the metadata in [item]. It reports a press through
/// [onTap]; the caller decides whether that opens a player, changes a queue,
/// or does nothing. A null callback leaves the row inert.
///
/// With [onPlayNext] or [onAddToQueue] set, the row ends in a menu offering
/// "Play next" and "Add to queue", each only when its callback is set.
///
/// Key prefixes: `music_track_<path>` on the row, `music_track_menu_<path>`
/// on its menu button, and `music_track_play_next_<path>` and
/// `music_track_add_to_queue_<path>` on the menu's rows.
///
/// ```dart
/// TrackListTile(
///   item: track,
///   coverBuilder: (context) => CachedNetworkImage(imageUrl: coverUrl),
///   onTap: openTrack,
///   onPlayNext: queue.playNext,
///   onAddToQueue: queue.addToQueue,
/// );
/// ```
class TrackListTile extends StatelessWidget {
  /// Creates a row for [item].
  const TrackListTile({
    required this.item,
    this.coverBuilder,
    this.onTap,
    this.onPlayNext,
    this.onAddToQueue,
    super.key,
  });

  /// The track metadata to render.
  final MusicTrackItem item;

  /// Builds the track's cover. Null shows [MusicCoverArt]'s placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called with [item] when the row is tapped. Null disables tapping.
  final ValueChanged<MusicTrackItem>? onTap;

  /// Called with [item] to play it straight after the track playing. Null
  /// leaves "Play next" out of the menu.
  final ValueChanged<MusicTrackItem>? onPlayNext;

  /// Called with [item] to add it to the end of the play queue. Null leaves
  /// "Add to queue" out of the menu.
  final ValueChanged<MusicTrackItem>? onAddToQueue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final metadata = [
      item.artist,
      item.album,
    ].where((part) => part.isNotEmpty).join(' · ');
    final duration = item.duration;
    final onTap = this.onTap;
    final onPlayNext = this.onPlayNext;
    final onAddToQueue = this.onAddToQueue;
    final durationText = duration == null
        ? null
        : Text(
            _formatDuration(duration),
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.mutedForeground,
            ),
          );

    return ListTile(
      key: ValueKey('music_track_${item.path}'),
      contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      minTileHeight: kMinInteractiveDimension,
      minVerticalPadding: tokens.spacingSm,
      horizontalTitleGap: tokens.spacingSm,
      titleTextStyle: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
      ),
      leading: SizedBox.square(
        dimension: 40,
        child: MusicCoverArt(
          semanticLabel: 'Cover for ${item.title}',
          coverBuilder: coverBuilder,
        ),
      ),
      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: metadata.isEmpty
          ? null
          : Text(
              metadata,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
      trailing: onPlayNext == null && onAddToQueue == null
          ? durationText
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?durationText,
                PopupMenuButton<ValueChanged<MusicTrackItem>>(
                  key: ValueKey('music_track_menu_${item.path}'),
                  tooltip: 'More options',
                  icon: const Icon(QuarkIcons.more_vert),
                  onSelected: (action) => action(item),
                  itemBuilder: (_) => [
                    if (onPlayNext != null)
                      PopupMenuItem(
                        key: ValueKey('music_track_play_next_${item.path}'),
                        value: onPlayNext,
                        child: quarkMenuLabel(
                          leading: const Icon(QuarkIcons.queue_play_next),
                          label: const Text('Play next'),
                        ),
                      ),
                    if (onAddToQueue != null)
                      PopupMenuItem(
                        key: ValueKey('music_track_add_to_queue_${item.path}'),
                        value: onAddToQueue,
                        child: quarkMenuLabel(
                          leading: const Icon(QuarkIcons.playlist_add),
                          label: const Text('Add to queue'),
                        ),
                      ),
                  ],
                ),
              ],
            ),
      onTap: onTap == null ? null : () => onTap(item),
    );
  }
}

String _formatDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '$minutes:$seconds';
}
