import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/show_quark_menu.dart';
import '../models/quark_menu_entry.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';
import 'music_track_item.dart';

/// One song row with cover art, tag metadata, and playback duration.
///
/// The tile draws only the metadata in [item]. It reports a press through
/// [onTap]; the caller decides whether that opens a player, changes a queue,
/// or does nothing. A null callback leaves the row inert.
///
/// With [onPlayNext], [onAddToQueue], [onAddToPlaylist], [onEditInfo], or
/// [editInfoDisabledReason] set, the row opens a context menu on right-click,
/// long-press, or its trailing menu button. When [onEditInfo] is null and
/// [editInfoDisabledReason] is set, "Edit info" appears disabled with
/// [editInfoDisabledReason] as its tooltip.
///
/// Key prefixes: `music_track_<path>` on the row, `music_track_menu_<path>`
/// on its menu button, and `music_track_play_next_<path>`,
/// `music_track_add_to_queue_<path>`, `music_track_add_to_playlist_<path>`,
/// and `music_track_edit_info_<path>` on the menu's rows.
///
/// ```dart
/// TrackListTile(
///   item: track,
///   coverBuilder: (context) => CachedNetworkImage(imageUrl: coverUrl),
///   onTap: openTrack,
///   onPlayNext: queue.playNext,
///   onAddToQueue: queue.addToQueue,
///   onAddToPlaylist: openAddToPlaylist,
///   onEditInfo: editTrackInfo,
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
    this.onAddToPlaylist,
    this.onEditInfo,
    this.editInfoDisabledReason,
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

  /// Called with [item] to add it to a user playlist. Null leaves "Add to
  /// playlist" out of the menu.
  final ValueChanged<MusicTrackItem>? onAddToPlaylist;

  /// Called with [item] to open its metadata editor. Null leaves "Edit info"
  /// out unless [editInfoDisabledReason] is provided.
  final ValueChanged<MusicTrackItem>? onEditInfo;

  /// Tooltip explaining why "Edit info" is disabled (for example, an
  /// unsupported audio format). Ignored when [onEditInfo] is non-null.
  final String? editInfoDisabledReason;

  List<QuarkMenuEntry> _menuEntries() {
    final onPlayNext = this.onPlayNext;
    final onAddToQueue = this.onAddToQueue;
    final onAddToPlaylist = this.onAddToPlaylist;
    final onEditInfo = this.onEditInfo;
    final disabledReason = editInfoDisabledReason;
    return [
      if (onPlayNext != null)
        QuarkMenuEntry(
          key: ValueKey('music_track_play_next_${item.path}'),
          icon: QuarkIcons.queue_play_next,
          label: 'Play next',
          onSelected: () => onPlayNext(item),
        ),
      if (onAddToQueue != null)
        QuarkMenuEntry(
          key: ValueKey('music_track_add_to_queue_${item.path}'),
          icon: QuarkIcons.playlist_add,
          label: 'Add to queue',
          onSelected: () => onAddToQueue(item),
        ),
      if (onAddToPlaylist != null)
        QuarkMenuEntry(
          key: ValueKey('music_track_add_to_playlist_${item.path}'),
          icon: QuarkIcons.queue_music,
          label: 'Add to playlist',
          onSelected: () => onAddToPlaylist(item),
        ),
      if (onEditInfo != null || disabledReason != null)
        QuarkMenuEntry(
          key: ValueKey('music_track_edit_info_${item.path}'),
          icon: QuarkIcons.edit_outlined,
          label: 'Edit info',
          tooltip: onEditInfo == null ? disabledReason : null,
          onSelected: onEditInfo == null ? null : () => onEditInfo(item),
        ),
    ];
  }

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
    final entries = _menuEntries();
    final hasMenu = entries.isNotEmpty;
    final durationText = duration == null
        ? null
        : Text(
            _formatDuration(duration),
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.mutedForeground,
            ),
          );

    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: hasMenu
          ? (details) => showQuarkMenu(
              context,
              position: details.globalPosition,
              entries: entries,
            )
          : null,
      onSecondaryTapUp: hasMenu
          ? (details) => showQuarkMenu(
              context,
              position: details.globalPosition,
              entries: entries,
            )
          : null,
      child: ListTile(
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
        trailing: !hasMenu
            ? durationText
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ?durationText,
                  Builder(
                    builder: (buttonContext) => IconButton(
                      key: ValueKey('music_track_menu_${item.path}'),
                      tooltip: 'More options',
                      icon: const Icon(QuarkIcons.more_vert),
                      onPressed: () => showQuarkMenu(
                        context,
                        position: quarkMenuAnchor(buttonContext),
                        entries: entries,
                      ),
                    ),
                  ),
                ],
              ),
        onTap: onTap == null ? null : () => onTap(item),
      ),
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
