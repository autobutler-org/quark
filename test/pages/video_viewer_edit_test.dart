import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/transcode_format.dart';
import 'package:quark/models/video_edit_state.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _ReadyVideoPlatform extends VideoPlayerPlatform {
  final StreamController<VideoEvent> _events = StreamController<VideoEvent>();

  @override
  Future<void> init() async {}

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => 1;

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    _events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 4),
        size: const Size(160, 90),
      ),
    );
    return _events.stream;
  }

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool preventsDisplaySleepDuringVideoPlayback,
  ) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

void main() {
  late StreamController<FileEvent> events;
  late JobsController jobs;

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    jobs = JobsController(
      listJobs: ({required kinds}) async => const [],
      cancelJob: (id) async => Job(
        id: id,
        kind: JobKinds.videoEdit,
        name: 'Edit clip.mp4',
        status: JobStatus.canceled,
        createdAt: DateTime.utc(2026),
      ),
      retryJob: (_) async {},
      events: () => events.stream,
      session: () => ValueNotifier('token'),
    )..start();
  });

  tearDown(() async {
    jobs.dispose();
    await events.close();
  });

  testWidgets('Edit video opens rotate/crop/color controls and queues Save', (
    tester,
  ) async {
    VideoPlayerPlatform.instance = _ReadyVideoPlatform();
    String? savedMode;
    int? savedDelta;
    VideoPlaybackEdits? savedEdits;

    await tester.pumpWidget(
      MaterialApp(
        home: VideoViewerPage(
          url: Uri.http('quark.test', '$apiBasePath/files/download', {
            'filePath': 'Movies/clip.mp4',
          }),
          name: 'clip.mp4',
          canAutoplay: () => false,
          loadPlayback: (relPath, {serial}) async => const PlaybackPosition(),
          savePlayback:
              (relPath, {serial, required position, required duration}) async =>
                  const PlaybackPosition(),
          setPlaybackWatched: (relPath, {serial, required watched}) async =>
              const PlaybackPosition(),
          loadTranscodeFormats: (relPath, {serial}) async =>
              const <TranscodeFormat>[],
          transcodeVideo: (relPath, {serial, required format}) async => 0,
          loadVideoEdit: (relPath, {serial}) async =>
              const VideoEditState(canBakeRotation: true),
          editVideo:
              (
                relPath, {
                serial,
                required mode,
                rotateDelta = 0,
                edits = VideoPlaybackEdits.none,
                destDir,
              }) async {
                savedMode = mode;
                savedDelta = rotateDelta;
                savedEdits = edits;
                return 99;
              },
          revertVideoEdit: (relPath, {serial}) async => false,
          jobs: jobs,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('video_viewer_edit')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(VideoEditControls), findsOneWidget);
    expect(find.byType(PhotoEditFinishBar), findsOneWidget);

    // Turn right once, switch to Crop and pick Square, then Save.
    await tester.tap(find.byKey(const ValueKey('video_edit_turn_right')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('video_edit_tab_crop')));
    await tester.pump();
    expect(find.byType(VideoCropOverlay), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('video_edit_crop_preset_square')),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
    await tester.pump();
    await tester.pump();

    expect(savedMode, 'replace');
    expect(savedDelta, 90);
    expect(savedEdits?.crop.isFull, isFalse);
    expect(find.byType(TrimProgress), findsOneWidget);
  });

  testWidgets('Revert to original shows when saved edits exist and confirms', (
    tester,
  ) async {
    VideoPlayerPlatform.instance = _ReadyVideoPlatform();
    var reverted = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: VideoViewerPage(
          url: Uri.http('quark.test', '$apiBasePath/files/download', {
            'filePath': 'Movies/clip.mp4',
          }),
          name: 'clip.mp4',
          canAutoplay: () => false,
          loadPlayback: (relPath, {serial}) async => const PlaybackPosition(),
          savePlayback:
              (relPath, {serial, required position, required duration}) async =>
                  const PlaybackPosition(),
          setPlaybackWatched: (relPath, {serial, required watched}) async =>
              const PlaybackPosition(),
          loadTranscodeFormats: (relPath, {serial}) async =>
              const <TranscodeFormat>[],
          transcodeVideo: (relPath, {serial, required format}) async => 0,
          loadVideoEdit: (relPath, {serial}) async => const VideoEditState(
            hasOriginal: false,
            hasEdits: true,
            canBakeRotation: true,
            edits: VideoPlaybackEdits(flipHorizontal: true),
          ),
          editVideo:
              (
                relPath, {
                serial,
                required mode,
                rotateDelta = 0,
                edits = VideoPlaybackEdits.none,
                destDir,
              }) async => 1,
          revertVideoEdit: (relPath, {serial}) async {
            reverted++;
            return false;
          },
          jobs: jobs,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('video_viewer_revert')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('video_viewer_revert')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('video_edit_revert_confirm')));
    await tester.pump();
    await tester.pump();

    expect(reverted, 1);
  });
}
