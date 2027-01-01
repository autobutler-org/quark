import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/classical_music_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/music/add_to_playlist_dialog.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/music/music_keyboard_shortcuts.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One composer's catalog at `/music/composers/<name>` (#2995): plain
/// breadcrumb, grouped **Works**, and **Albums & other tracks** for any tracks
/// lacking a `WORK` tag so a composer page never comes back empty.
///
/// Key prefixes: `music_back`, `classical_breadcrumb`,
/// `classical_work_<workKey>`, and `music_track_<path>`.
class ClassicalComposerPage extends StatefulWidget {
  /// Creates the page for [name]. [controller] and [player] are injectable
  /// for tests.
  const ClassicalComposerPage({
    required this.name,
    this.controller,
    this.player,
    super.key,
  });

  /// Credited composer display name.
  final String name;

  /// Injectable page controller; defaults to real services when null.
  final ClassicalComposerController? controller;

  /// The player controlled by keyboard shortcuts; the app's own when null.
  final MusicPlayerController? player;

  @override
  State<ClassicalComposerPage> createState() => _ClassicalComposerPageState();
}

class _ClassicalComposerPageState extends State<ClassicalComposerPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final ClassicalComposerController _controller =
      widget.controller ?? ClassicalComposerController(composer: widget.name);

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

  void _play(MusicTrack track, List<MusicTrack> queue) {
    PlayQueueController.instance.playFrom(
      queue,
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
        from: AppRoutes.musicComposer(widget.name),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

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
            tooltip: 'Back to composers',
            onPressed: () => context.go(AppRoutes.musicTab(MusicTab.composers)),
          ),
        ],
        drawer: const AppDrawer(activeSection: QuarkDrawerSection.music),
        body: RefreshIndicator(
          onRefresh: manualRefresh,
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) {
              if (isInitialLoad && !_controller.loaded) {
                return const Center(child: QuarkLoader());
              }
              if (_controller.error != null) {
                return Center(
                  child: Padding(
                    padding: EdgeInsets.all(tokens.spacingLg),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          Errors.classicalComposer(_controller.error),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                        SizedBox(height: tokens.spacingMd),
                        FilledButton(
                          key: const ValueKey('classical_composer_retry'),
                          onPressed: manualRefresh,
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                );
              }
              final works = _controller.works;
              final otherTracks = _controller.otherTracks;
              final fallbackTracks = works.isEmpty
                  ? _controller.tracks
                  : otherTracks;

              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  ClassicalBreadcrumb(
                    segments: ['Composers', widget.name],
                    onSelect: (index) {
                      if (index == 0) {
                        context.go(AppRoutes.musicTab(MusicTab.composers));
                      }
                    },
                  ),
                  const Divider(height: 1),
                  if (works.isNotEmpty) ...[
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        tokens.spacingMd,
                        tokens.spacingMd,
                        tokens.spacingMd,
                        tokens.spacingXs,
                      ),
                      child: Text(
                        'Works',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.mutedForeground,
                        ),
                      ),
                    ),
                    for (var i = 0; i < works.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      ClassicalWorkTile(
                        item: ClassicalWorkItem(
                          workKey: works[i].workKey,
                          title: works[i].title,
                          composer: works[i].composer,
                          catalogNo: works[i].catalogNo,
                          recordingCount: works[i].recordingCount,
                          trackCount: works[i].trackCount,
                        ),
                        showComposer: false,
                        coverBuilder: MusicCover.builder(
                          works[i].coverPath,
                          works[i].coverSerial,
                        ),
                        onTap: (workKey) =>
                            context.go(AppRoutes.musicWork(workKey)),
                      ),
                    ],
                  ],
                  if (fallbackTracks.isNotEmpty) ...[
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        tokens.spacingMd,
                        tokens.spacingLg,
                        tokens.spacingMd,
                        tokens.spacingXs,
                      ),
                      child: Text(
                        'Albums & other tracks',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.mutedForeground,
                        ),
                      ),
                    ),
                    for (var i = 0; i < fallbackTracks.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      TrackListTile(
                        item: musicTrackItem(fallbackTracks[i]),
                        coverBuilder: fallbackTracks[i].hasCover
                            ? MusicCover.builder(
                                fallbackTracks[i].relPath,
                                fallbackTracks[i].serial,
                              )
                            : null,
                        onTap: (_) => _play(fallbackTracks[i], fallbackTracks),
                        onPlayNext: (_) => PlayQueueController.instance
                            .playNext(fallbackTracks[i]),
                        onAddToQueue: (_) => PlayQueueController.instance
                            .addToQueue(fallbackTracks[i]),
                        onAddToPlaylist: (_) =>
                            showAddTrackToPlaylist(context, fallbackTracks[i]),
                      ),
                    ],
                  ],
                  if (works.isEmpty && fallbackTracks.isEmpty)
                    const EmptyStateWidget(
                      icon: QuarkIcons.music_note,
                      headline: 'No tracks found for this composer',
                      subtext:
                          'Tracks credited to this composer will appear here once indexed.',
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
