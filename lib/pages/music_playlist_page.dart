import 'dart:typed_data';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/music_playlist_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/music/music_keyboard_shortcuts.dart';
import 'package:quark/widgets/music/music_load_state.dart';
import 'package:quark/widgets/music/music_playlist_header.dart';
import 'package:quark/widgets/music/playlist_io_export_dialog_host.dart';
import 'package:quark/widgets/music/playlist_name_dialog.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One user-owned `.m3u8` playlist (#4371), at `/music/playlists/<name>`:
/// ordered tracks with drag-to-reorder, track removal, rename, delete,
/// greyed-out missing tracks, and playback through [PlayQueueController].
///
/// Key prefixes: `music_back` on the bar's way back to Playlists,
/// `music_playlist_play`, `music_playlist_export`, `music_playlist_rename`,
/// `music_playlist_delete`, and `music_playlist_track_<index>` on each track
/// row.
class MusicPlaylistPage extends StatefulWidget {
  /// Creates the detail page for playlist [name]. [controller], [queue], and
  /// [onSaveBytesToFile] are injectable for tests.
  const MusicPlaylistPage({
    required this.name,
    this.controller,
    this.queue,
    this.player,
    this.onSaveBytesToFile,
    super.key,
  });

  /// The playlist's display name.
  final String name;

  /// The page's state; real services when null.
  final MusicPlaylistController? controller;

  /// The play queue used on playback; the app's own when null.
  final PlayQueueController? queue;

  /// The player controlled by keyboard shortcuts; the app's own when null.
  final MusicPlayerController? player;

  /// Saves exported playlist bytes; defaults to [FilesService.saveBytesToFile].
  final Future<String?> Function(Uint8List bytes, String fileName)?
  onSaveBytesToFile;

  @override
  State<MusicPlaylistPage> createState() => _MusicPlaylistPageState();
}

class _MusicPlaylistPageState extends State<MusicPlaylistPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final MusicPlaylistController _controller =
      widget.controller ?? MusicPlaylistController(name: widget.name);

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) EventsService.instance.start();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _startPlayback(
    List<MusicTrack> playable,
    MusicTrack track, {
    int? startIndex,
  }) {
    if (playable.isEmpty) return;
    final queue = widget.queue ?? PlayQueueController.instance;
    queue.playFrom(
      playable,
      track,
      startIndex: startIndex,
      source: MusicQueueSource(
        kind: MusicQueueContextKind.playlist,
        title: _controller.name,
        id: _controller.name,
      ),
    );
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        track.relPath,
        serial: track.serial,
        from: AppRoutes.musicPlaylist(_controller.name),
      ),
    );
  }

  void _playEntry(int trackIndex, MusicPlaylistTrack entry) {
    final playable = _controller.playableTracks;
    var playableIndex = -1;
    for (var i = 0; i <= trackIndex && i < _controller.tracks.length; i++) {
      if (!_controller.tracks[i].missing) playableIndex++;
    }
    if (playableIndex >= 0 && playableIndex < playable.length) {
      _startPlayback(
        playable,
        playable[playableIndex],
        startIndex: playableIndex,
      );
      return;
    }
    final match = playable.firstWhere(
      (t) => t.serial == entry.serial && t.relPath == entry.relPath,
      orElse: entry.toMusicTrack,
    );
    _startPlayback(playable, match);
  }

  void _playAll() {
    final playable = _controller.playableTracks;
    if (playable.isEmpty) return;
    _startPlayback(playable, playable.first, startIndex: 0);
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    final error = await _controller.reorder(oldIndex, newIndex);
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Errors.playlist(error, 'reorder the playlist'))),
    );
  }

  Future<void> _removeAt(int index) async {
    final error = await _controller.removeAt(index);
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Errors.playlist(error, 'remove the track'))),
    );
  }

  Future<void> _rename() async {
    final nextName = await showPlaylistNameDialog(
      context,
      title: 'Rename playlist',
      submitLabel: 'Rename',
      initialName: _controller.name,
    );
    if (nextName == null || !mounted) return;
    final result = await _controller.rename(nextName);
    if (!mounted) return;
    if (result.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Errors.playlist(result.error, 'rename the playlist')),
        ),
      );
      return;
    }
    final renamed = result.name;
    if (renamed != null && renamed != widget.name) {
      context.go(AppRoutes.musicPlaylist(renamed));
    }
  }

  Future<void> _export() async {
    final savedFile = await showPlaylistIoExportDialog(
      context,
      playlistName: _controller.name,
      onFetchBytes: (format) => _controller.export(format: format),
      onSaveBytes: widget.onSaveBytesToFile ?? FilesService.saveBytesToFile,
    );
    if (savedFile == null || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Exported $savedFile')));
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete playlist?'),
        content: Text(
          'Delete "${_controller.name}"? Your audio files will not be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('music_playlist_confirm_delete'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final error = await _controller.delete();
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Errors.playlist(error, 'delete the playlist'))),
      );
      return;
    }
    context.go(AppRoutes.musicTab(MusicTab.playlists));
  }

  MusicTrackItem _trackItem(MusicPlaylistTrack track) => MusicTrackItem(
    path: track.relPath,
    serial: track.serial,
    title: track.title,
    artist: track.artist,
    album: track.album,
    duration: track.durationMs > 0
        ? Duration(milliseconds: track.durationMs)
        : null,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return MusicKeyboardShortcuts(
      player: widget.player,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final playlist = _controller.playlist;
          final tracks = _controller.tracks;
          final playable = _controller.playableTracks;
          return QuarkPageScaffold(
            title: _controller.name,
            icon: QuarkIcons.queue_music,
            onRefresh: manualRefresh,
            isRefreshing: isRefreshing,
            actions: [
              QuarkBarIconButton(
                key: const ValueKey('music_back'),
                icon: QuarkIcons.arrow_back,
                tooltip: 'Back to playlists',
                onPressed: () =>
                    context.go(AppRoutes.musicTab(MusicTab.playlists)),
              ),
            ],
            drawer: const AppDrawer(activeSection: QuarkDrawerSection.music),
            body: RefreshIndicator(
              onRefresh: manualRefresh,
              child: MusicLoadState(
                loading: isInitialLoad && playlist == null,
                error: _controller.error,
                action: 'load the playlist',
                onRetry: manualRefresh,
                child: playlist == null
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MusicPlaylistHeader(
                            playlist: playlist,
                            onPlay: playable.isEmpty ? null : _playAll,
                            onExport: _export,
                            onRename: _rename,
                            onDelete: _delete,
                            disabled: _controller.isSaving,
                          ),
                          const Divider(height: 1),
                          Expanded(
                            child: tracks.isEmpty
                                ? ListView(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    children: [
                                      Padding(
                                        padding: EdgeInsets.all(
                                          tokens.spacingXl,
                                        ),
                                        child: Text(
                                          'No songs in this playlist yet. Add '
                                          'songs from your library.',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            color: tokens.mutedForeground,
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : ReorderableListView.builder(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    buildDefaultDragHandles: false,
                                    itemCount: tracks.length,
                                    onReorderItem: _reorder,
                                    itemBuilder: (context, index) {
                                      final entry = tracks[index];
                                      return PlaylistTrackTile(
                                        key: ValueKey(
                                          'playlist_row_${index}_${entry.serial}_${entry.relPath}',
                                        ),
                                        item: _trackItem(entry),
                                        index: index,
                                        missing: entry.missing,
                                        coverBuilder:
                                            !entry.missing && entry.hasCover
                                            ? MusicCover.builder(
                                                entry.relPath,
                                                entry.serial,
                                              )
                                            : null,
                                        onTap: entry.missing
                                            ? null
                                            : (_) => _playEntry(index, entry),
                                        onRemove: () => _removeAt(index),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
              ),
            ),
          );
        },
      ),
    );
  }
}
