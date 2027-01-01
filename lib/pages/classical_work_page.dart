import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/classical_music_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/music/music_keyboard_shortcuts.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One classical work's comparison page at `/music/works/<workKey>` (#2995):
/// plain breadcrumb (`Composers > Beethoven > Symphony No. 5`) and one
/// [ClassicalRecordingCard] per recording, with one-tap **Play whole work**
/// queueing movements in order with shuffle turned off.
///
/// Key prefixes: `music_back`, `classical_breadcrumb`,
/// `classical_recording_<recordingKey>`,
/// `classical_recording_play_<recordingKey>`,
/// `classical_recording_performer_<recordingKey>_<name>` on each performer's
/// link to their own page, and `classical_movement_<path>`.
class ClassicalWorkPage extends StatefulWidget {
  /// Creates the page for [workKey]. [controller], [queue], and [player] are
  /// injectable for tests.
  const ClassicalWorkPage({
    required this.workKey,
    this.controller,
    this.queue,
    this.player,
    super.key,
  });

  /// Canonical work key.
  final String workKey;

  /// Injectable controller; defaults to real services when null.
  final ClassicalWorkController? controller;

  /// Injectable play queue; defaults to [PlayQueueController.instance].
  final PlayQueueController? queue;

  /// The player controlled by keyboard shortcuts; the app's own when null.
  final MusicPlayerController? player;

  @override
  State<ClassicalWorkPage> createState() => _ClassicalWorkPageState();
}

class _ClassicalWorkPageState extends State<ClassicalWorkPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final ClassicalWorkController _controller =
      widget.controller ?? ClassicalWorkController(workKey: widget.workKey);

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

  void _playRecording(
    MusicWorkDetail detail,
    MusicRecording recording, {
    MusicTrack? startTrack,
  }) {
    if (recording.movements.isEmpty) return;
    final first = startTrack ?? recording.movements.first;
    final playQueue = widget.queue ?? PlayQueueController.instance;
    playQueue.playFrom(
      recording.movements,
      first,
      shuffleMode: MusicQueueShuffleMode.off,
      source: MusicQueueSource(
        kind: MusicQueueContextKind.work,
        title: detail.title,
        id: detail.workKey,
      ),
    );
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        first.relPath,
        serial: first.serial,
        from: AppRoutes.musicWork(widget.workKey),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return MusicKeyboardShortcuts(
      player: widget.player,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final detail = _controller.detail;
          final composer = detail?.composer.trim() ?? '';
          final primaryComposer = composer.split(';').first.trim();

          return QuarkPageScaffold(
            title: detail?.title ?? 'Work',
            icon: QuarkIcons.music_note,
            onRefresh: manualRefresh,
            isRefreshing: isRefreshing,
            actions: [
              QuarkBarIconButton(
                key: const ValueKey('music_back'),
                icon: QuarkIcons.arrow_back,
                tooltip: primaryComposer.isNotEmpty
                    ? 'Back to $primaryComposer'
                    : 'Back to works',
                onPressed: () => context.go(
                  primaryComposer.isNotEmpty
                      ? AppRoutes.musicComposer(primaryComposer)
                      : AppRoutes.musicTab(MusicTab.works),
                ),
              ),
            ],
            drawer: const AppDrawer(activeSection: QuarkDrawerSection.music),
            body: RefreshIndicator(
              onRefresh: manualRefresh,
              child: isInitialLoad && !_controller.loaded
                  ? const Center(child: QuarkLoader())
                  : _controller.error != null || detail == null
                  ? Center(
                      child: Padding(
                        padding: EdgeInsets.all(tokens.spacingLg),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              Errors.classicalWork(_controller.error),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium,
                            ),
                            SizedBox(height: tokens.spacingMd),
                            FilledButton(
                              key: const ValueKey('classical_work_retry'),
                              onPressed: manualRefresh,
                              child: const Text('Try again'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.only(bottom: tokens.spacingXl),
                      children: [
                        ClassicalBreadcrumb(
                          segments: [
                            if (primaryComposer.isNotEmpty) ...[
                              'Composers',
                              primaryComposer,
                            ] else
                              'Works',
                            detail.title,
                          ],
                          onSelect: (index) {
                            if (primaryComposer.isNotEmpty) {
                              if (index == 0) {
                                context.go(
                                  AppRoutes.musicTab(MusicTab.composers),
                                );
                              } else if (index == 1) {
                                context.go(
                                  AppRoutes.musicComposer(primaryComposer),
                                );
                              }
                            } else if (index == 0) {
                              context.go(AppRoutes.musicTab(MusicTab.works));
                            }
                          },
                        ),
                        const Divider(height: 1),
                        Padding(
                          padding: EdgeInsets.all(tokens.spacingMd),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (
                                var i = 0;
                                i < detail.recordings.length;
                                i++
                              ) ...[
                                if (i > 0) SizedBox(height: tokens.spacingMd),
                                ClassicalRecordingCard(
                                  recording: ClassicalRecordingItem(
                                    recordingKey:
                                        detail.recordings[i].recordingKey,
                                    albumKey: detail.recordings[i].albumKey,
                                    albumTitle: detail.recordings[i].albumTitle,
                                    year: detail.recordings[i].year,
                                    conductor: detail.recordings[i].conductor,
                                    ensemble: detail.recordings[i].ensemble,
                                    soloist: detail.recordings[i].soloist,
                                    albumArtist:
                                        detail.recordings[i].albumArtist,
                                    duration:
                                        detail.recordings[i].durationMs > 0
                                        ? Duration(
                                            milliseconds:
                                                detail.recordings[i].durationMs,
                                          )
                                        : null,
                                    movements: [
                                      for (final m
                                          in detail.recordings[i].movements)
                                        ClassicalMovementItem(
                                          path: m.relPath,
                                          serial: m.serial,
                                          title: m.title,
                                          movementName: m.movementName,
                                          movementNo: m.movementNo,
                                          duration: m.durationMs > 0
                                              ? Duration(
                                                  milliseconds: m.durationMs,
                                                )
                                              : null,
                                        ),
                                    ],
                                  ),
                                  coverBuilder: MusicCover.builder(
                                    detail.recordings[i].coverPath,
                                    detail.recordings[i].coverSerial,
                                  ),
                                  expanded: _controller.isExpanded(
                                    detail.recordings[i].recordingKey,
                                  ),
                                  onToggleExpanded: () =>
                                      _controller.toggleExpanded(
                                        detail.recordings[i].recordingKey,
                                      ),
                                  onPlayWork: () => _playRecording(
                                    detail,
                                    detail.recordings[i],
                                  ),
                                  onMovementTap: (movement) {
                                    final track = detail.recordings[i].movements
                                        .firstWhere(
                                          (t) => t.relPath == movement.path,
                                          orElse: () => detail
                                              .recordings[i]
                                              .movements
                                              .first,
                                        );
                                    _playRecording(
                                      detail,
                                      detail.recordings[i],
                                      startTrack: track,
                                    );
                                  },
                                  onPerformerTap: (name) =>
                                      context.go(AppRoutes.musicArtist(name)),
                                  onOpenAlbum:
                                      detail.recordings[i].albumKey.isNotEmpty
                                      ? () => context.go(
                                          AppRoutes.musicAlbum(
                                            detail.recordings[i].albumKey,
                                          ),
                                        )
                                      : null,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
          );
        },
      ),
    );
  }
}
