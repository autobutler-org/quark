import 'dart:typed_data';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/smart_playlist_controller.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/smart_playlist.dart';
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
import 'package:quark/widgets/music/playlist_io_export_dialog_host.dart';
import 'package:quark/widgets/music/playlist_name_dialog.dart';
import 'package:quark/widgets/music/smart_playlist_editor_dialog.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Paginated detail page for one smart playlist (`/music/smart-playlists/<name>`,
/// #3001): displays its plain-English rule summary, matching tracks loaded page
/// by page from the server, Play, Edit rules, Save as playlist, Export
/// (including `.nsp` rules), Rename, and Delete.
///
/// Key prefixes: `music_back` on the bar back button, `smart_playlist_header`,
/// `smart_playlist_play`, `smart_playlist_edit`, `smart_playlist_snapshot`,
/// `smart_playlist_export`, `smart_playlist_rename`, `smart_playlist_delete`,
/// and `smart_playlist_load_more`.
class SmartPlaylistPage extends StatefulWidget {
  /// Creates the smart playlist detail page for [name]. [controller], [queue],
  /// and [onSaveBytesToFile] are injectable for tests.
  const SmartPlaylistPage({
    required this.name,
    this.controller,
    this.queue,
    this.player,
    this.onSaveBytesToFile,
    super.key,
  });

  /// Smart playlist display name.
  final String name;

  /// Injectable controller; real services when null.
  final SmartPlaylistController? controller;

  /// Injectable play queue; the app's own when null.
  final PlayQueueController? queue;

  /// The player controlled by keyboard shortcuts; the app's own when null.
  final MusicPlayerController? player;

  /// Saves exported bytes; defaults to [FilesService.saveBytesToFile].
  final Future<String?> Function(Uint8List bytes, String fileName)?
  onSaveBytesToFile;

  @override
  State<SmartPlaylistPage> createState() => _SmartPlaylistPageState();
}

class _SmartPlaylistPageState extends State<SmartPlaylistPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final SmartPlaylistController _controller =
      widget.controller ?? SmartPlaylistController(name: widget.name);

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

  void _startPlayback(MusicTrack track, {int? startIndex}) {
    final playable = _controller.playableTracks;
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
        from: AppRoutes.musicSmartPlaylist(_controller.name),
      ),
    );
  }

  void _playAll() {
    final playable = _controller.playableTracks;
    if (playable.isEmpty) return;
    _startPlayback(playable.first, startIndex: 0);
  }

  Future<void> _editRules() async {
    final detail = _controller.detail;
    if (detail == null) return;
    final updatedName = await showSmartPlaylistEditorDialog(
      context,
      initialDraft: detail.spec.toDraft(name: _controller.name),
      isEditing: true,
      onPreview: _controller.preview,
      onSave: (name, spec) async {
        final outcome = await _controller.update(newName: name, spec: spec);
        return outcome.error;
      },
    );
    if (updatedName != null && updatedName != widget.name && mounted) {
      context.go(AppRoutes.musicSmartPlaylist(updatedName));
    }
  }

  Future<void> _saveSnapshot() async {
    final targetName = await showPlaylistNameDialog(
      context,
      title: 'Save as playlist',
      submitLabel: 'Save',
      initialName: '${_controller.name} (Copy)',
    );
    if (targetName == null || !mounted) return;
    final outcome = await _controller.saveSnapshot(targetName);
    if (!mounted) return;
    if (outcome.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Errors.smartPlaylist(outcome.error, 'save the playlist'),
          ),
        ),
      );
      return;
    }
    final saved = outcome.playlist;
    if (saved != null) {
      context.go(AppRoutes.musicPlaylist(saved.name));
    }
  }

  Future<void> _export() async {
    final savedFile = await showPlaylistIoExportDialog(
      context,
      playlistName: _controller.name,
      options: smartPlaylistExportOptions,
      onFetchBytes: (format) => _controller.export(format: format),
      onSaveBytes: widget.onSaveBytesToFile ?? FilesService.saveBytesToFile,
    );
    if (savedFile == null || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Exported $savedFile')));
  }

  Future<void> _rename() async {
    final nextName = await showPlaylistNameDialog(
      context,
      title: 'Rename smart playlist',
      submitLabel: 'Rename',
      initialName: _controller.name,
    );
    if (nextName == null || !mounted) return;
    final outcome = await _controller.update(newName: nextName);
    if (!mounted) return;
    if (outcome.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            Errors.smartPlaylist(outcome.error, 'rename the smart playlist'),
          ),
        ),
      );
      return;
    }
    final renamed = outcome.name;
    if (renamed != null && renamed != widget.name) {
      context.go(AppRoutes.musicSmartPlaylist(renamed));
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete smart playlist?'),
        content: Text(
          'Delete "${_controller.name}"? Your audio files will not be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('smart_playlist_confirm_delete'),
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
        SnackBar(
          content: Text(
            Errors.smartPlaylist(error, 'delete the smart playlist'),
          ),
        ),
      );
      return;
    }
    context.go(AppRoutes.musicTab(MusicTab.playlists));
  }

  MusicTrackItem _trackItem(SmartPlaylistTrack entry) => MusicTrackItem(
    path: entry.track.relPath,
    serial: entry.track.serial,
    title: entry.track.title,
    artist: entry.track.artist,
    album: entry.track.album,
    duration: entry.track.durationMs > 0
        ? Duration(milliseconds: entry.track.durationMs)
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
          final detail = _controller.detail;
          final tracks = _controller.tracks;
          final hasMore = _controller.hasMore;
          return QuarkPageScaffold(
            title: _controller.name,
            icon: QuarkIcons.tune,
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
                loading: isInitialLoad && detail == null,
                error: _controller.error,
                action: 'load the smart playlist',
                onRetry: manualRefresh,
                child: detail == null
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SmartPlaylistHeader(
                            ruleSummary: _controller.ruleSummary,
                            totalCount: _controller.total,
                            onPlay: tracks.isEmpty ? null : _playAll,
                            onEditRules: _editRules,
                            onSaveSnapshot: tracks.isEmpty
                                ? null
                                : _saveSnapshot,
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
                                          'No songs match these rules yet. Edit '
                                          'the rules or listen to more music.',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            color: tokens.mutedForeground,
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : ListView.builder(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    itemCount:
                                        tracks.length + (hasMore ? 1 : 0),
                                    itemBuilder: (context, index) {
                                      if (index >= tracks.length) {
                                        return Padding(
                                          padding: EdgeInsets.all(
                                            tokens.spacingMd,
                                          ),
                                          child: Center(
                                            child: _controller.isLoadingMore
                                                ? const QuarkLoader(size: 20)
                                                : OutlinedButton(
                                                    key: const ValueKey(
                                                      'smart_playlist_load_more',
                                                    ),
                                                    onPressed:
                                                        _controller.loadMore,
                                                    child: Text(
                                                      'Load more '
                                                      '(${tracks.length} of '
                                                      '${_controller.total})',
                                                    ),
                                                  ),
                                          ),
                                        );
                                      }
                                      final entry = tracks[index];
                                      return TrackListTile(
                                        item: _trackItem(entry),
                                        coverBuilder: entry.track.hasCover
                                            ? MusicCover.builder(
                                                entry.track.relPath,
                                                entry.track.serial,
                                              )
                                            : null,
                                        onTap: (_) => _startPlayback(
                                          entry.track,
                                          startIndex: index,
                                        ),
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
