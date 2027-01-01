import 'dart:async';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/music_tag_editor_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/file_browser/upload_conflict_prompt.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/music/add_to_playlist_dialog.dart';
import 'package:quark/widgets/music/music_keyboard_shortcuts.dart';
import 'package:quark/widgets/music/music_library_body.dart';
import 'package:quark/widgets/music/music_tag_editor_dialog_host.dart';
import 'package:quark/widgets/music/playlist_io_actions.dart';
import 'package:quark/widgets/music/playlist_io_export_dialog_host.dart';
import 'package:quark/widgets/music/playlist_name_dialog.dart';
import 'package:quark/widgets/music/smart_playlist_editor_dialog.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Music page (#3283, #4371): the Quark's music library in five tabs,
/// Songs, Albums, Artists, Genres, and Playlists, each with its own URL, and a
/// search over every tag. A song opens in the audio player; an album, artist,
/// or playlist opens its own page. Tapping a genre filters Songs to it.
///
/// It fetches again when the Quark says the library changed.
class MusicPage extends StatefulWidget {
  /// Creates the page on [tab]. [controller], [onPickPlaylistFile], and
  /// [onSaveBytesToFile] are injectable for tests.
  const MusicPage({
    this.tab = MusicTab.songs,
    this.onTabSelected,
    this.controller,
    this.player,
    this.onPickPlaylistFile,
    this.onSaveBytesToFile,
    super.key,
  });

  /// The tab to show.
  final MusicTab tab;

  /// Called with the tab the user picked. Null keeps the choice in the view.
  final ValueChanged<MusicTab>? onTabSelected;

  /// The page's state; the real services when null.
  final MusicController? controller;

  /// The player controlled by keyboard shortcuts; the app's own when null.
  final MusicPlayerController? player;

  /// Picks a playlist file to import; defaults to [pickPlaylistFile].
  final Future<PickedPlaylistFile?> Function()? onPickPlaylistFile;

  /// Saves exported playlist bytes; defaults to [FilesService.saveBytesToFile].
  final Future<String?> Function(Uint8List bytes, String fileName)?
  onSaveBytesToFile;

  @override
  State<MusicPage> createState() => _MusicPageState();
}

class _MusicPageState extends State<MusicPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final MusicController _controller =
      widget.controller ?? MusicController();
  final _search = TextEditingController();
  late final StreamSubscription<String> _uploadReports;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) EventsService.instance.start();
    // The field also notifies on a cursor move; only new text searches.
    _search.addListener(() {
      if (_search.text.trim() != _controller.query) {
        _controller.search(_search.text);
      }
    });
    _uploadReports = _controller.uploadReports.listen((report) {
      if (mounted) showMessage(context, report);
    });
    // Uploading a song whose name the Music folder already has asks, as Books
    // and Files do; the queue outlives the page, so whichever is open answers.
    UploadManager.instance.conflictResolver = _askAboutNameClash;
  }

  Future<UploadConflictAnswer> _askAboutNameClash(
    String fileName, {
    required bool offerApplyToAll,
  }) async {
    if (!mounted) return const UploadConflictAnswer(choice: null);
    return showUploadConflictDialog(
      context,
      fileName,
      offerApplyToAll: offerApplyToAll,
    );
  }

  @override
  void dispose() {
    if (UploadManager.instance.conflictResolver == _askAboutNameClash) {
      UploadManager.instance.conflictResolver = null;
    }
    unawaited(_uploadReports.cancel());
    _search.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() => _controller.refresh();

  void _selectTab(MusicTab tab) => widget.onTabSelected?.call(tab);

  /// Plays [track] with the rest of the list it was tapped in queued after
  /// it: an explicit [queue], the search results while searching, else the
  /// songs.
  void _play(
    MusicTrack track, {
    List<MusicTrack>? queue,
    MusicQueueSource? source,
  }) {
    final searching = _controller.query.isNotEmpty;
    final genre = _controller.genre;
    final resolvedSource =
        source ??
        (searching
            ? MusicQueueSource(
                kind: MusicQueueContextKind.search,
                title: 'Search: ${_controller.query}',
                id: _controller.query,
              )
            : genre != null && genre.isNotEmpty
            ? MusicQueueSource(
                kind: MusicQueueContextKind.genre,
                title: genre,
                id: genre,
              )
            : const MusicQueueSource(
                kind: MusicQueueContextKind.library,
                title: 'All songs',
              ));
    PlayQueueController.instance.playFrom(
      queue ??
          (searching
              ? [for (final hit in _controller.results) hit.track]
              : _controller.tracks),
      track,
      source: resolvedSource,
    );
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        track.relPath,
        serial: track.serial,
        from: AppRoutes.musicTab(widget.tab),
      ),
    );
  }

  void _filterGenre(String genre) {
    _controller.filterGenre(genre);
    _selectTab(MusicTab.songs);
  }

  Future<void> _pickMusic() async {
    final List<PendingUpload> files;
    try {
      files = await _controller.pickMusic();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'upload your music'));
      }
      return;
    }
    await _uploadMusic(files);
  }

  Future<void> _dropMusic(List<DropItem> items) async {
    final List<PendingUpload> files;
    try {
      files = _controller.filesFromDrop(items);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'read the dropped files'));
      }
      return;
    }
    await _uploadMusic(files);
  }

  /// Uploads the audio files among [files] and says what happened: how many
  /// are on their way, and how many were skipped.
  Future<void> _uploadMusic(List<PendingUpload> files) async {
    if (files.isEmpty || !mounted) return;
    final UploadMusicOutcome? outcome;
    try {
      outcome = await _controller.uploadMusic(
        files,
        chooseDrive: (targets, initial, notice) async => mounted
            ? showDeviceUploadPicker(
                context,
                targets,
                initial: initial,
                notice: notice,
              )
            : null,
      );
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'upload your music'));
      }
      return;
    }
    if (outcome == null || !mounted) return;
    final (:uploaded, :refused) = outcome;
    showMessage(
      context,
      [
        if (uploaded > 0)
          uploaded == 1
              ? 'Uploading 1 song. It shows up here when it is ready.'
              : 'Uploading $uploaded songs. They show up here as they are '
                    'ready.',
        if (refused > 0) Errors.notMusic(refused),
      ].join(' '),
    );
  }

  Future<void> _scan() async {
    final error = await _controller.rescan();
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Errors.message(error, 'scan your music'))),
    );
  }

  Future<void> _editTrackInfo(MusicTrack track) async {
    final saved = await showMusicTagEditor(
      context,
      controller: MusicTagEditorController.forTrack(
        relPath: track.relPath,
        serial: track.serial,
      ),
      subtitle: track.relPath.split('/').last,
    );
    if (saved && mounted) {
      await _controller.refresh();
    }
  }

  Future<void> _editAlbumInfo(MusicAlbum album) async {
    final saved = await showMusicTagEditor(
      context,
      controller: MusicTagEditorController.forAlbum(albumKey: album.key),
      title: 'Edit album info',
    );
    if (saved && mounted) {
      await _controller.refresh();
    }
  }

  Future<void> _createPlaylist() async {
    final name = await showPlaylistNameDialog(
      context,
      title: 'New playlist',
      submitLabel: 'Create',
    );
    if (name == null || !mounted) return;
    final error = await _controller.createPlaylist(name);
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(Errors.playlist(error, 'create the playlist'))),
    );
  }

  Future<void> _importPlaylist() async {
    final picker = widget.onPickPlaylistFile ?? pickPlaylistFile;
    final picked = await picker();
    if (picked == null || !mounted) return;
    final name = await showPlaylistNameDialog(
      context,
      title: 'Import playlist',
      submitLabel: 'Import',
      initialName: defaultImportedPlaylistName(picked.name),
    );
    if (name == null || !mounted) return;
    final outcome = await _controller.importPlaylist(
      picked.bytes,
      name: name,
      filename: picked.name,
    );
    if (!mounted) return;
    if (outcome.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Errors.playlistImport(outcome.error))),
      );
      return;
    }
    final result = outcome.result;
    if (result == null) return;
    await showPlaylistIoResultDialog(
      context,
      result: result,
      onOpenPlaylist: () =>
          context.go(AppRoutes.musicPlaylist(result.playlist.name)),
    );
  }

  bool _isSmartPlaylist(String name) =>
      _controller.playlists.any((p) => p.name == name && p.isSmart);

  void _openPlaylist(String name) {
    if (_isSmartPlaylist(name)) {
      context.go(AppRoutes.musicSmartPlaylist(name));
      return;
    }
    context.go(AppRoutes.musicPlaylist(name));
  }

  Future<void> _createSmartPlaylist() async {
    final createdName = await showSmartPlaylistEditorDialog(
      context,
      onPreview: _controller.previewSmartPlaylist,
      onSave: _controller.createSmartPlaylist,
    );
    if (createdName != null && mounted) {
      context.go(AppRoutes.musicSmartPlaylist(createdName));
    }
  }

  Future<void> _editSmartPlaylist(String name) async {
    try {
      final detail = await _controller.getSmartPlaylist(name);
      if (!mounted) return;
      await showSmartPlaylistEditorDialog(
        context,
        initialDraft: detail.spec.toDraft(name: detail.name),
        isEditing: true,
        onPreview: _controller.previewSmartPlaylist,
        onSave: (nextName, spec) => _controller.updateSmartPlaylist(
          name,
          newName: nextName != name ? nextName : null,
          spec: spec,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Errors.smartPlaylist(e, 'load the smart playlist')),
        ),
      );
    }
  }

  Future<void> _exportPlaylist(String name) async {
    final isSmart = _isSmartPlaylist(name);
    final savedFile = await showPlaylistIoExportDialog(
      context,
      playlistName: name,
      options: isSmart
          ? smartPlaylistExportOptions
          : defaultPlaylistExportOptions,
      onFetchBytes: (format) =>
          _controller.exportPlaylist(name, format: format),
      onSaveBytes: widget.onSaveBytesToFile ?? FilesService.saveBytesToFile,
    );
    if (savedFile == null || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Exported $savedFile')));
  }

  Future<void> _renamePlaylist(String name) async {
    final isSmart = _isSmartPlaylist(name);
    final nextName = await showPlaylistNameDialog(
      context,
      title: isSmart ? 'Rename smart playlist' : 'Rename playlist',
      submitLabel: 'Rename',
      initialName: name,
    );
    if (nextName == null || !mounted) return;
    final error = isSmart
        ? await _controller.updateSmartPlaylist(name, newName: nextName)
        : await _controller.renamePlaylist(name, nextName);
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isSmart
              ? Errors.smartPlaylist(error, 'rename the smart playlist')
              : Errors.playlist(error, 'rename the playlist'),
        ),
      ),
    );
  }

  Future<void> _deletePlaylist(String name) async {
    final isSmart = _isSmartPlaylist(name);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(isSmart ? 'Delete smart playlist?' : 'Delete playlist?'),
        content: Text('Delete "$name"? Your audio files will not be deleted.'),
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
    final error = isSmart
        ? await _controller.deleteSmartPlaylist(name)
        : await _controller.deletePlaylist(name);
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isSmart
              ? Errors.smartPlaylist(error, 'delete the smart playlist')
              : Errors.playlist(error, 'delete the playlist'),
        ),
      ),
    );
  }

  Future<void> _addTrackToPlaylist(MusicTrack track) async {
    final added = await showAddTrackToPlaylist(context, track);
    if (added && mounted) await _controller.refresh();
  }

  Future<void> _addAlbumToPlaylist(MusicAlbum album) async {
    final added = await showAddAlbumToPlaylist(
      context,
      albumKey: album.key,
      albumTitle: album.title,
    );
    if (added && mounted) await _controller.refresh();
  }

  @override
  Widget build(BuildContext context) {
    return MusicKeyboardShortcuts(
      player: widget.player,
      child: QuarkPageScaffold(
        title: 'Music',
        icon: QuarkIcons.music_note,
        onRefresh: manualRefresh,
        isRefreshing: isRefreshing,
        drawer: const AppDrawer(activeSection: QuarkDrawerSection.music),
        // A phone's bar has no refresh button, so the lists pull to refresh
        // (#4150). They sit in a tab view, one scrollable deeper than the
        // indicator listens by default.
        body: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final status = _controller.status;
            final loading = isInitialLoad && status == null;
            final isEmptyReady =
                !loading &&
                _controller.error == null &&
                _controller.query.isEmpty &&
                status != null &&
                status.trackCount == 0 &&
                !status.isScanning &&
                _controller.playlists.isEmpty &&
                widget.tab != MusicTab.playlists;
            return UploadDropZone(
              enabled: isEmptyReady,
              onDrop: _dropMusic,
              child: RefreshIndicator(
                onRefresh: manualRefresh,
                notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
                child: MusicLibraryBody(
                  controller: _controller,
                  loading: loading,
                  tab: widget.tab,
                  searchController: _search,
                  onTabSelected: _selectTab,
                  onRetry: manualRefresh,
                  onTrackTap: _play,
                  onEditTrackInfo: _editTrackInfo,
                  onHistoryTrackTap: (track, queue) => _play(
                    track,
                    queue: queue,
                    source: const MusicQueueSource(
                      kind: MusicQueueContextKind.history,
                      title: 'Recently played',
                    ),
                  ),
                  onAlbumTap: (key) => context.go(AppRoutes.musicAlbum(key)),
                  onEditAlbumInfo: _editAlbumInfo,
                  onArtistTap: (name) =>
                      context.go(AppRoutes.musicArtist(name)),
                  onGenreTap: _filterGenre,
                  onClearGenre: () => _controller.filterGenre(null),
                  onPlaylistTap: _openPlaylist,
                  onCreatePlaylist: _createPlaylist,
                  onCreateSmartPlaylist: _createSmartPlaylist,
                  onEditSmartPlaylist: _editSmartPlaylist,
                  onImportPlaylist: _importPlaylist,
                  onExportPlaylist: _exportPlaylist,
                  onRenamePlaylist: _renamePlaylist,
                  onDeletePlaylist: _deletePlaylist,
                  onAddTrackToPlaylist: _addTrackToPlaylist,
                  onAddAlbumToPlaylist: _addAlbumToPlaylist,
                  onComposerTap: (name) =>
                      context.go(AppRoutes.musicComposer(name)),
                  onWorkTap: (workKey) =>
                      context.go(AppRoutes.musicWork(workKey)),
                  onUpload: _pickMusic,
                  onScan: AppSettings.instance.isAdmin.value ? _scan : null,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
