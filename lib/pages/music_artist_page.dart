import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/classical_music_controller.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/music_tag_editor_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/music/classical_person_recording_list.dart';
import 'package:quark/widgets/music/classical_work_list.dart';
import 'package:quark/widgets/music/music_album_grid.dart';
import 'package:quark/widgets/music/music_keyboard_shortcuts.dart';
import 'package:quark/widgets/music/music_load_state.dart';
import 'package:quark/widgets/music/music_tag_editor_dialog_host.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One musician of the music library (#3283), at `/music/artists/<name>`:
/// their albums and their songs, one tab each.
///
/// A musician with classical credits (#2995) gets a tab for each kind they
/// hold as well: **Works composed**, and **Recordings** for what they
/// conducted or performed on, each with their part beside it. Someone who
/// is only a conductor or a soloist, and so has no album of their own, sees
/// those tabs alone. A recording opens its work's page, or its album when
/// the tracks carry no work.
///
/// Key prefixes: `music_back` on the bar's way back to Artists,
/// `music_album_<albumKey>` on each album, `music_track_<path>` on each
/// song, `classical_work_<workKey>` on each composed work and
/// `classical_person_recording_<role>_<recordingKey>` on each recording.
class MusicArtistPage extends StatefulWidget {
  /// Creates the page for the musician [name]. [controller],
  /// [personController], and [player] are for tests.
  const MusicArtistPage({
    required this.name,
    this.controller,
    this.personController,
    this.player,
    super.key,
  });

  /// The musician to show.
  final String name;

  /// The albums and songs; the real services when null.
  final MusicController? controller;

  /// The classical credits; the real services when null.
  final ClassicalPersonController? personController;

  /// The player controlled by keyboard shortcuts; the app's own when null.
  final MusicPlayerController? player;

  @override
  State<MusicArtistPage> createState() => _MusicArtistPageState();
}

class _MusicArtistPageState extends State<MusicArtistPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final MusicController _controller =
      widget.controller ?? MusicController(artist: widget.name);
  late final ClassicalPersonController _person =
      widget.personController ?? ClassicalPersonController(name: widget.name);
  late final Listenable _state = Listenable.merge([_controller, _person]);

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) EventsService.instance.start();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    if (widget.personController == null) _person.dispose();
    super.dispose();
  }

  @override
  Future<void> refresh() =>
      Future.wait([_controller.refresh(), _person.refresh()]);

  /// Whether the musician has neither an album nor a song of their own.
  bool get _hasNoAlbumsOrSongs =>
      _controller.tracks.isEmpty && _controller.albums.isEmpty;

  /// Opens [recording]'s work, or its album when its tracks carry no work.
  void _openRecording(MusicPersonRecording recording) {
    if (recording.workKey.isNotEmpty) {
      context.go(AppRoutes.musicWork(recording.workKey));
    } else if (recording.albumKey.isNotEmpty) {
      context.go(AppRoutes.musicAlbum(recording.albumKey));
    }
  }

  /// Plays [track] with the rest of the page's songs queued after it.
  void _play(MusicTrack track) {
    PlayQueueController.instance.playFrom(
      _controller.tracks,
      track,
      source: MusicQueueSource(
        kind: MusicQueueContextKind.artist,
        title: widget.name,
        id: widget.name,
      ),
    );
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        track.relPath,
        serial: track.serial,
        from: AppRoutes.musicArtist(widget.name),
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

  @override
  Widget build(BuildContext context) {
    return MusicKeyboardShortcuts(
      player: widget.player,
      child: QuarkPageScaffold(
        title: widget.name,
        icon: QuarkIcons.person_outline,
        onRefresh: manualRefresh,
        isRefreshing: isRefreshing,
        actions: [
          QuarkBarIconButton(
            key: const ValueKey('music_back'),
            icon: QuarkIcons.arrow_back,
            tooltip: 'Back to artists',
            onPressed: () => context.go(AppRoutes.musicTab(MusicTab.artists)),
          ),
        ],
        drawer: const AppDrawer(activeSection: QuarkDrawerSection.music),
        body: RefreshIndicator(
          onRefresh: manualRefresh,
          notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
          child: ListenableBuilder(
            listenable: _state,
            builder: (context, _) => MusicLoadState(
              loading:
                  isInitialLoad && _hasNoAlbumsOrSongs && !_person.hasCredits,
              error:
                  _controller.error ??
                  (_hasNoAlbumsOrSongs && !_person.hasCredits
                      ? _person.error
                      : null),
              action: 'load the artist',
              onRetry: manualRefresh,
              child: QuarkTabView(
                tabs: [
                  if (!_hasNoAlbumsOrSongs || !_person.hasCredits) ...[
                    QuarkTab(
                      label: 'Albums',
                      child: MusicAlbumGrid(
                        albums: _controller.albums,
                        onTap: (key) => context.go(AppRoutes.musicAlbum(key)),
                        onEditInfo: _editAlbumInfo,
                      ),
                    ),
                    QuarkTab(
                      label: 'Songs',
                      child: MusicTrackList(
                        tracks: _controller.tracks,
                        onTap: _play,
                        onEditInfo: _editTrackInfo,
                      ),
                    ),
                  ],
                  if (_person.worksComposed.isNotEmpty)
                    QuarkTab(
                      label: 'Works composed',
                      child: ClassicalWorkList(
                        works: _person.worksComposed,
                        showComposer: false,
                        onTap: (workKey) =>
                            context.go(AppRoutes.musicWork(workKey)),
                      ),
                    ),
                  if (_person.recordingsPerformed.isNotEmpty)
                    QuarkTab(
                      label: 'Recordings',
                      child: ClassicalPersonRecordingList(
                        recordings: _person.recordingsPerformed,
                        onTap: _openRecording,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
