import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/music_tag_editor_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/music/add_to_playlist_dialog.dart';
import 'package:quark/widgets/music/classical_album_track_list.dart';
import 'package:quark/widgets/music/music_keyboard_shortcuts.dart';
import 'package:quark/widgets/music/music_load_state.dart';
import 'package:quark/widgets/music/music_tag_editor_dialog_host.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One album of the music library (#3283), at `/music/albums/<albumKey>`:
/// its songs in album order, each opening in the audio player.
///
/// Key prefixes: `music_back` on the bar's way back to Albums, and
/// `music_track_<path>` on each song.
class MusicAlbumPage extends StatefulWidget {
  /// Creates the page for the album [albumKey]. [controller] and [player] are
  /// for tests.
  const MusicAlbumPage({
    required this.albumKey,
    this.controller,
    this.player,
    super.key,
  });

  /// The album to show.
  final String albumKey;

  /// The page's state; the real services when null.
  final MusicController? controller;

  /// The player controlled by keyboard shortcuts; the app's own when null.
  final MusicPlayerController? player;

  @override
  State<MusicAlbumPage> createState() => _MusicAlbumPageState();
}

class _MusicAlbumPageState extends State<MusicAlbumPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final MusicController _controller =
      widget.controller ?? MusicController(albumKey: widget.albumKey);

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

  /// Plays [track] with the rest of the page's songs queued after it.
  void _play(MusicTrack track) {
    final albumTitle = _controller.tracks.firstOrNull?.album ?? '';
    PlayQueueController.instance.playFrom(
      _controller.tracks,
      track,
      source: MusicQueueSource(
        kind: MusicQueueContextKind.album,
        title: albumTitle,
        id: widget.albumKey,
      ),
    );
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        track.relPath,
        serial: track.serial,
        from: AppRoutes.musicAlbum(widget.albumKey),
      ),
    );
  }

  void _playWork(List<MusicTrack> movements, String workTitle) {
    if (movements.isEmpty) return;
    final first = movements.first;
    PlayQueueController.instance.playFrom(
      movements,
      first,
      shuffleMode: MusicQueueShuffleMode.off,
      source: MusicQueueSource(
        kind: MusicQueueContextKind.work,
        title: workTitle,
        id: first.workKey,
      ),
    );
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        first.relPath,
        serial: first.serial,
        from: AppRoutes.musicAlbum(widget.albumKey),
      ),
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

  Future<void> _editAlbumInfo() async {
    final saved = await showMusicTagEditor(
      context,
      controller: MusicTagEditorController.forAlbum(albumKey: widget.albumKey),
      title: 'Edit album info',
    );
    if (saved && mounted) {
      await _controller.refresh();
    }
  }

  void _addAlbumToPlaylist() {
    final tracks = _controller.tracks;
    if (tracks.isEmpty) return;
    showAddToPlaylistDialog(
      context,
      tracks: [for (final t in tracks) (serial: t.serial, relPath: t.relPath)],
      label: tracks.first.album.isEmpty ? 'album' : tracks.first.album,
    );
  }

  @override
  Widget build(BuildContext context) {
    final phone = QuarkAppBar.isCompact(context);
    return MusicKeyboardShortcuts(
      player: widget.player,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) => QuarkPageScaffold(
          title: _controller.tracks.firstOrNull?.album ?? 'Album',
          icon: QuarkIcons.disc_full,
          onRefresh: manualRefresh,
          isRefreshing: isRefreshing,
          actions: [
            if (_controller.tracks.isNotEmpty)
              if (phone)
                QuarkBarMenuButton(
                  buttonKey: const ValueKey('music_album_more'),
                  icon: QuarkIcons.more_vert,
                  tooltip: 'More options',
                  menuChildren: [
                    MenuItemButton(
                      key: const ValueKey('music_album_add_to_playlist'),
                      leadingIcon: const Icon(QuarkIcons.queue_music),
                      onPressed: _addAlbumToPlaylist,
                      child: const Text('Add album to playlist'),
                    ),
                    MenuItemButton(
                      key: const ValueKey('music_album_edit_info'),
                      leadingIcon: const Icon(QuarkIcons.edit_outlined),
                      onPressed: _editAlbumInfo,
                      child: const Text('Edit album info'),
                    ),
                  ],
                )
              else ...[
                QuarkBarIconButton(
                  key: const ValueKey('music_album_add_to_playlist'),
                  icon: QuarkIcons.queue_music,
                  tooltip: 'Add album to playlist',
                  onPressed: _addAlbumToPlaylist,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('music_album_edit_info'),
                  icon: QuarkIcons.edit_outlined,
                  tooltip: 'Edit album info',
                  onPressed: _editAlbumInfo,
                ),
              ],
            QuarkBarIconButton(
              key: const ValueKey('music_back'),
              icon: QuarkIcons.arrow_back,
              tooltip: 'Back to albums',
              onPressed: () => context.go(AppRoutes.musicTab(MusicTab.albums)),
            ),
          ],
          drawer: const AppDrawer(activeSection: QuarkDrawerSection.music),
          body: RefreshIndicator(
            onRefresh: manualRefresh,
            child: MusicLoadState(
              loading: isInitialLoad && _controller.tracks.isEmpty,
              error: _controller.error,
              action: 'load the album',
              onRetry: manualRefresh,
              child: ClassicalAlbumTrackList(
                tracks: _controller.tracks,
                onTrackTap: _play,
                onPlayWork: _playWork,
                onOpenWork: (workKey) =>
                    context.go(AppRoutes.musicWork(workKey)),
                onEditInfo: _editTrackInfo,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
