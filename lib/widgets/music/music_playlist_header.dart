import 'package:material_ui/material_ui.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Header above the tracks on [MusicPlaylistPage] showing track and missing
/// counts plus Play, Export, Rename, and Delete actions (#4371, #3001).
///
/// Keys: `music_playlist_play`, `music_playlist_export`,
/// `music_playlist_rename`, and `music_playlist_delete`.
class MusicPlaylistHeader extends StatelessWidget {
  /// Displays summary metadata and actions for [playlist].
  const MusicPlaylistHeader({
    required this.playlist,
    required this.onPlay,
    required this.onRename,
    required this.onDelete,
    this.onExport,
    this.disabled = false,
    super.key,
  });

  /// Loaded playlist details.
  final MusicPlaylist playlist;

  /// Plays the playlist from its first available track. Null disables Play.
  final VoidCallback? onPlay;

  /// Opens the export format dialog. Null hides Export.
  final VoidCallback? onExport;

  /// Opens the rename dialog.
  final VoidCallback onRename;

  /// Opens the delete confirmation dialog.
  final VoidCallback onDelete;

  /// Disables mutating buttons while a save is in flight.
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final summary = [
      '${playlist.trackCount} '
          '${playlist.trackCount == 1 ? 'track' : 'tracks'}',
      if (playlist.missingCount > 0) '${playlist.missingCount} missing',
    ].join(' · ');

    return Padding(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            summary,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
          ),
          SizedBox(height: tokens.spacingSm),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              FilledButton.icon(
                key: const ValueKey('music_playlist_play'),
                onPressed: disabled ? null : onPlay,
                icon: const Icon(QuarkIcons.play_arrow, size: 18),
                label: const Text('Play'),
              ),
              if (onExport != null)
                OutlinedButton.icon(
                  key: const ValueKey('music_playlist_export'),
                  onPressed: disabled ? null : onExport,
                  icon: const Icon(QuarkIcons.download_outlined, size: 18),
                  label: const Text('Export'),
                ),
              OutlinedButton.icon(
                key: const ValueKey('music_playlist_rename'),
                onPressed: disabled ? null : onRename,
                icon: const Icon(QuarkIcons.edit_outlined, size: 18),
                label: const Text('Rename'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('music_playlist_delete'),
                onPressed: disabled ? null : onDelete,
                icon: const Icon(QuarkIcons.delete_outline, size: 18),
                label: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
