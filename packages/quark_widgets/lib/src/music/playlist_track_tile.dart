import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';
import 'music_track_item.dart';

/// One track row inside a playlist with a drag handle for reordering, a remove
/// action, and greyed-out styling when the underlying audio file is missing.
///
/// Use inside a `ReorderableListView` with `buildDefaultDragHandles: false`;
/// [ReorderableDragStartListener] is bound to [index] when [reorderable] is
/// true. Missing tracks cannot be tapped to play, but stay reorderable and
/// removable.
///
/// Key prefixes: `music_playlist_track_<index>` on the row,
/// `music_playlist_track_drag_<index>` on the drag handle, and
/// `music_playlist_track_remove_<index>` on the remove button.
///
/// ```dart
/// PlaylistTrackTile(
///   item: track,
///   index: 0,
///   missing: false,
///   onTap: playTrack,
///   onRemove: () => removeAt(0),
/// );
/// ```
class PlaylistTrackTile extends StatelessWidget {
  /// Creates a playlist track row at [index].
  const PlaylistTrackTile({
    required this.item,
    required this.index,
    this.missing = false,
    this.coverBuilder,
    this.onTap,
    this.onRemove,
    this.reorderable = true,
    super.key,
  });

  /// The track metadata to display.
  final MusicTrackItem item;

  /// Position in the playlist, passed to [ReorderableDragStartListener].
  final int index;

  /// Whether the file is missing or unreadable; greyed out and inert to taps.
  final bool missing;

  /// Builds the track's cover. Ignored when [missing] is true.
  final WidgetBuilder? coverBuilder;

  /// Called with [item] when an available row is tapped.
  final ValueChanged<MusicTrackItem>? onTap;

  /// Called when the remove button is pressed. Null hides the remove button.
  final VoidCallback? onRemove;

  /// Whether to show the drag handle bound to [index].
  final bool reorderable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final metadata = [
      item.artist,
      item.album,
    ].where((part) => part.isNotEmpty).join(' · ');
    final subtitleText = missing
        ? (metadata.isEmpty ? 'Missing file' : '$metadata · Missing file')
        : metadata;
    final duration = item.duration;
    final onTap = missing ? null : this.onTap;
    final onRemove = this.onRemove;

    return ListTile(
      key: ValueKey('music_playlist_track_$index'),
      contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
      minTileHeight: kMinInteractiveDimension,
      minVerticalPadding: tokens.spacingSm,
      horizontalTitleGap: tokens.spacingSm,
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (reorderable)
            ReorderableDragStartListener(
              key: ValueKey('music_playlist_track_drag_$index'),
              index: index,
              child: Padding(
                padding: EdgeInsets.only(right: tokens.spacingSm),
                child: Icon(
                  QuarkIcons.custom_order,
                  size: 20,
                  color: tokens.mutedForeground,
                ),
              ),
            ),
          Opacity(
            opacity: missing ? 0.45 : 1.0,
            child: SizedBox.square(
              dimension: 40,
              child: MusicCoverArt(
                semanticLabel: 'Cover for ${item.title}',
                coverBuilder: missing ? null : coverBuilder,
              ),
            ),
          ),
        ],
      ),
      title: Text(
        item.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: FontWeight.w500,
          color: missing ? tokens.mutedForeground : null,
        ),
      ),
      subtitle: subtitleText.isEmpty
          ? null
          : Text(
              subtitleText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (duration != null)
            Text(
              _formatTrackDuration(duration),
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
          if (onRemove != null)
            IconButton(
              key: ValueKey('music_playlist_track_remove_$index'),
              tooltip: 'Remove from playlist',
              icon: Icon(
                QuarkIcons.delete_outline,
                size: 20,
                color: tokens.mutedForeground,
              ),
              onPressed: onRemove,
            ),
        ],
      ),
      onTap: onTap == null ? null : () => onTap(item),
    );
  }
}

String _formatTrackDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '$minutes:$seconds';
}
