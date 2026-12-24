import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_menu_label.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';

/// One user playlist row with cover art, name, track count, optional missing
/// track indicator, and an export/rename/delete context menu.
///
/// The tile renders only the values passed to it and reports user actions
/// through [onTap], [onExport], [onRename], and [onDelete].
///
/// Key prefixes: `music_playlist_<name>` on the row,
/// `music_playlist_menu_<name>` on its menu button, and
/// `music_playlist_export_<name>`, `music_playlist_rename_<name>`, and
/// `music_playlist_delete_<name>` on the menu items.
///
/// ```dart
/// PlaylistListTile(
///   name: 'Road Trip',
///   trackCount: 12,
///   missingCount: 1,
///   duration: const Duration(minutes: 42),
///   onTap: openPlaylist,
///   onExport: exportPlaylist,
///   onRename: renamePlaylist,
///   onDelete: deletePlaylist,
/// );
/// ```
class PlaylistListTile extends StatelessWidget {
  /// Creates a row for the playlist [name].
  const PlaylistListTile({
    required this.name,
    required this.trackCount,
    this.missingCount = 0,
    this.duration,
    this.coverBuilder,
    this.onTap,
    this.onExport,
    this.onRename,
    this.onDelete,
    super.key,
  });

  /// The playlist's display name.
  final String name;

  /// Total entries in the playlist, including missing tracks.
  final int trackCount;

  /// Number of entries whose files are missing or unreadable.
  final int missingCount;

  /// Total known playing duration, or null when empty or unknown.
  final Duration? duration;

  /// Builds the playlist's cover art. Null shows [MusicCoverArt]'s placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called with [name] when the row is tapped.
  final ValueChanged<String>? onTap;

  /// Called with [name] to export the playlist. Null omits "Export".
  final ValueChanged<String>? onExport;

  /// Called with [name] to rename the playlist. Null omits "Rename".
  final ValueChanged<String>? onRename;

  /// Called with [name] to delete the playlist. Null omits "Delete".
  final ValueChanged<String>? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final duration = this.duration;
    final onTap = this.onTap;
    final onExport = this.onExport;
    final onRename = this.onRename;
    final onDelete = this.onDelete;

    final subtitleParts = [
      '$trackCount ${trackCount == 1 ? 'track' : 'tracks'}',
      if (duration != null && duration > Duration.zero)
        _formatPlaylistDuration(duration),
      if (missingCount > 0) '$missingCount missing',
    ];

    return ListTile(
      key: ValueKey('music_playlist_$name'),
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
          semanticLabel: 'Cover for $name',
          coverBuilder: coverBuilder,
        ),
      ),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        subtitleParts.join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: tokens.mutedForeground,
        ),
      ),
      trailing: onExport == null && onRename == null && onDelete == null
          ? null
          : PopupMenuButton<ValueChanged<String>>(
              key: ValueKey('music_playlist_menu_$name'),
              tooltip: 'More options',
              icon: const Icon(QuarkIcons.more_vert),
              onSelected: (action) => action(name),
              itemBuilder: (_) => [
                if (onExport != null)
                  PopupMenuItem(
                    key: ValueKey('music_playlist_export_$name'),
                    value: onExport,
                    child: quarkMenuLabel(
                      leading: const Icon(QuarkIcons.download_outlined),
                      label: const Text('Export'),
                    ),
                  ),
                if (onRename != null)
                  PopupMenuItem(
                    key: ValueKey('music_playlist_rename_$name'),
                    value: onRename,
                    child: quarkMenuLabel(
                      leading: const Icon(QuarkIcons.edit_outlined),
                      label: const Text('Rename'),
                    ),
                  ),
                if (onDelete != null)
                  PopupMenuItem(
                    key: ValueKey('music_playlist_delete_$name'),
                    value: onDelete,
                    child: quarkMenuLabel(
                      leading: const Icon(QuarkIcons.delete_outline),
                      label: const Text('Delete'),
                    ),
                  ),
              ],
            ),
      onTap: onTap == null ? null : () => onTap(name),
    );
  }
}

String _formatPlaylistDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '$minutes:$seconds';
}
