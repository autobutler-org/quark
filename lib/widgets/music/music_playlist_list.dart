import 'package:material_ui/material_ui.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Scrolling list of the signed-in user's `.m3u8` and smart `.nsp` playlists on
/// `/music/playlists`, with "New playlist", "New smart playlist", and "Import"
/// actions at the top (#4371, #3001).
///
/// Key prefixes: `music_new_playlist` on the create button,
/// `music_new_smart_playlist` on the smart playlist button,
/// `music_import_playlist` on the import button, and
/// `music_playlist_<name>` on each row from [PlaylistListTile].
class MusicPlaylistList extends StatelessWidget {
  /// Lists [playlists] in order with create, smart-playlist, import, export,
  /// open, rename, and delete callbacks.
  const MusicPlaylistList({
    required this.playlists,
    required this.onTap,
    required this.onCreate,
    required this.onRename,
    required this.onDelete,
    this.onCreateSmartPlaylist,
    this.onEditSmartPlaylist,
    this.onImport,
    this.onExport,
    super.key,
  });

  /// The signed-in user's playlists.
  final List<MusicPlaylistSummary> playlists;

  /// Called with the tapped playlist's name.
  final ValueChanged<String> onTap;

  /// Called when the user taps "New playlist".
  final VoidCallback onCreate;

  /// Called when the user taps "New smart playlist". Null hides the button.
  final VoidCallback? onCreateSmartPlaylist;

  /// Called with a smart playlist's name to edit its rules.
  final ValueChanged<String>? onEditSmartPlaylist;

  /// Called when the user taps "Import". Null hides the button.
  final VoidCallback? onImport;

  /// Called with the playlist name to export. Null omits "Export" in the menu.
  final ValueChanged<String>? onExport;

  /// Called with the playlist name to rename.
  final ValueChanged<String> onRename;

  /// Called with the playlist name to delete.
  final ValueChanged<String> onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final header = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingSm,
      ),
      child: Wrap(
        spacing: tokens.spacingSm,
        runSpacing: tokens.spacingSm,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Text(
            '${playlists.length} '
            '${playlists.length == 1 ? 'playlist' : 'playlists'}',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
          ),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              if (onImport != null)
                QuarkBarChip(
                  key: const ValueKey('music_import_playlist'),
                  icon: QuarkIcons.upload_rounded,
                  label: 'Import',
                  tooltip: 'Import a playlist file',
                  onPressed: onImport,
                ),
              if (onCreateSmartPlaylist != null)
                QuarkBarChip(
                  key: const ValueKey('music_new_smart_playlist'),
                  icon: QuarkIcons.tune,
                  label: 'New smart playlist',
                  tooltip: 'Create a smart playlist that updates itself',
                  onPressed: onCreateSmartPlaylist,
                ),
              QuarkBarChip(
                key: const ValueKey('music_new_playlist'),
                icon: QuarkIcons.add,
                label: 'New playlist',
                tooltip: 'Create a new playlist',
                onPressed: onCreate,
              ),
            ],
          ),
        ],
      ),
    );

    if (playlists.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          header,
          Padding(
            padding: EdgeInsets.all(tokens.spacingXl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  QuarkIcons.queue_music,
                  size: 40,
                  color: tokens.mutedForeground,
                ),
                SizedBox(height: tokens.spacingSm),
                Text(
                  'No playlists yet',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                SizedBox(height: tokens.spacingXs),
                Text(
                  'Create a playlist, set up a smart playlist that updates '
                  'itself, or import one from another app.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: playlists.length + 1,
      separatorBuilder: (_, i) =>
          i == 0 ? const Divider(height: 1) : const Divider(height: 1),
      itemBuilder: (context, i) {
        if (i == 0) return header;
        final playlist = playlists[i - 1];
        return PlaylistListTile(
          name: playlist.name,
          isSmart: playlist.isSmart,
          ruleSummary: playlist.ruleSummary,
          trackCount: playlist.trackCount,
          missingCount: playlist.missingCount,
          duration: playlist.durationMs > 0
              ? Duration(milliseconds: playlist.durationMs)
              : null,
          coverBuilder: !playlist.isSmart && playlist.coverPath.isNotEmpty
              ? MusicCover.builder(playlist.coverPath, playlist.coverSerial)
              : null,
          onTap: onTap,
          onEditRules: playlist.isSmart ? onEditSmartPlaylist : null,
          onExport: onExport,
          onRename: onRename,
          onDelete: onDelete,
        );
      },
    );
  }
}
