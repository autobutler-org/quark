import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/transcode_format.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/jobs/job_finish_announcer.dart';
import 'package:quark/widgets/video_viewer/inline_video_player.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// The sparse-GOP fixture the Go trim tests cut (`h264-gop72.mp4`): four
/// seconds with keyframes at 0 and 3 seconds only.
const _videoLength = Duration(seconds: 4);

/// A [VideoPlayerPlatform] whose one player opens a [_videoLength] video.
class _ReadyPlatform extends VideoPlayerPlatform {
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
        duration: _videoLength,
        size: const Size(128, 72),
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

/// Drives Save Clip on the video viewer against a fake Quark, so the start
/// the trim job reports reaches the confirmation through the real service,
/// job model, controller and the app's job announcer: the last hops #3430
/// says can lose it. Since #3426 a trim is a job: the POST answers with its
/// id, the bar shows its progress with a Cancel, and the toast comes from the
/// job's completion. The Go tests in `internal/videos` pin the hops before
/// (which start each cut reports).
void main() {
  late List<Map<String, dynamic>> requests;
  late Completer<http.Response> answer;
  late StreamController<FileEvent> events;
  late List<Job> served;
  late List<int> canceled;
  late JobsController jobs;

  setUp(() {
    requests = [];
    served = [];
    canceled = [];
    resetSharedHttpClient();
    // The answer is made per request, inside the widget test's fake clock:
    // one made here would complete on the real microtask queue, which a pump
    // never drains.
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      answer = Completer<http.Response>();
      return answer.future;
    });
    events = StreamController<FileEvent>.broadcast();
  });

  tearDown(() async {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    await events.close();
  });

  Future<PlaybackPosition> noPosition() async => const PlaybackPosition();

  const requested = Duration(milliseconds: 1800);
  const requestedEnd = Duration(milliseconds: 3500);

  /// The trim job as the Quark describes it.
  Map<String, dynamic> trimJob(
    String status, {
    double progress = 0,
    Map<String, Object?>? detail,
  }) => {
    'id': 7,
    'kind': JobKinds.videoTrim,
    'lane': 'copy',
    'name': 'Trim clip.mp4',
    'params': {
      'relPath': 'Movies/clip.mp4',
      'serial': 'USB1',
      'startMs': requested.inMilliseconds,
      'endMs': requestedEnd.inMilliseconds,
    },
    'detail': ?detail,
    'status': status,
    'progress': progress,
    'createdAt': '2026-12-13T10:00:00Z',
  };

  void emit(String kind, Map<String, dynamic> job) {
    served = [Job.fromJson(job)];
    events.add(FileEvent(kind: kind, path: '', data: job));
  }

  Future<void> pumpViewer(WidgetTester tester) async {
    VideoPlayerPlatform.instance = _ReadyPlatform();
    jobs = JobsController(
      listJobs: ({required kinds}) async => served,
      cancelJob: (id) async {
        canceled.add(id);
        return Job.fromJson(trimJob('canceled'));
      },
      retryJob: (_) async {},
      events: () => events.stream,
      session: () => ValueNotifier('token'),
    )..start();
    addTearDown(jobs.dispose);
    final messenger = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: messenger,
        home: JobFinishAnnouncer(
          controller: jobs,
          messengerKey: messenger,
          onNavigate: (_) {},
          child: VideoViewerPage(
            url: Uri.http('quark.test', '$apiBasePath/files/download', {
              'filePath': 'Movies/clip.mp4',
              'serial': 'USB1',
            }),
            name: 'clip.mp4',
            canAutoplay: () => false,
            loadPlayback: (relPath, {serial}) => noPosition(),
            savePlayback:
                (relPath, {serial, required position, required duration}) =>
                    noPosition(),
            setPlaybackWatched: (relPath, {serial, required watched}) =>
                noPosition(),
            loadTranscodeFormats: (relPath, {serial}) async =>
                const <TranscodeFormat>[],
            transcodeVideo: (relPath, {serial, required format}) async => 0,
            jobs: jobs,
          ),
        ),
      ),
    );
    // Bounded pumps: a progress bar never settles.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Opens the trim bar and sets its handles to [start] and [end], the way a
  /// drag does: through the callbacks the page hands the player.
  Future<void> setHandles(
    WidgetTester tester,
    Duration start,
    Duration end,
  ) async {
    await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('video_viewer_trim')));
    await tester.pump();
    await tester.pump();
    final player = tester.widget<InlineVideoPlayer>(
      find.byType(InlineVideoPlayer),
    );
    final total = _videoLength.inMilliseconds;
    player.onTrimStartChanged!(start.inMilliseconds / total);
    player.onTrimEndChanged!(end.inMilliseconds / total);
    await tester.pump();
  }

  /// Lets an answered request or an event travel through the client,
  /// service, controllers and page.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  Future<void> saveClip(WidgetTester tester) async {
    await tester.tap(find.text('Save Clip'));
    await tester.pump();
  }

  http.Response queued() => http.Response(jsonEncode({'jobId': 7}), 202);

  // Each start is one the Go tests derive from the fixture's keyframe table
  // for the same 1.8-3.5s request.
  final reports = [
    (
      name: 'an MP4 clip shown from the requested start names only the file',
      actualStartMs: requested.inMilliseconds,
      message: 'Clip saved as clip_trimmed.mp4.',
    ),
    (
      name: 'a clip that starts on the keyframe before says where',
      actualStartMs: 0,
      message:
          'Clip saved as clip_trimmed.mp4. It starts at 0:00 instead of '
          '0:01, the closest point this video can be cut.',
    ),
    (
      name: 'a keyframe start that shows as the same second claims no move',
      actualStartMs: 1000,
      message: 'Clip saved as clip_trimmed.mp4.',
    ),
  ];

  for (final report in reports) {
    testWidgets(report.name, (tester) async {
      await pumpViewer(tester);
      await setHandles(tester, requested, requestedEnd);
      await saveClip(tester);

      expect(requests, [
        {
          'relPath': 'Movies/clip.mp4',
          'serial': 'USB1',
          'startMs': requested.inMilliseconds,
          'endMs': requestedEnd.inMilliseconds,
        },
      ]);

      answer.complete(queued());
      await settle(tester);
      emit('job_progress', trimJob('running', progress: 0.6));
      await settle(tester);
      expect(find.text('60%'), findsOneWidget);
      expect(find.textContaining('Clip saved'), findsNothing);

      emit(
        'job_completed',
        trimJob(
          'completed',
          progress: 1,
          detail: {
            'relPath': 'Movies/clip_trimmed.mp4',
            'actualStartMs': report.actualStartMs,
          },
        ),
      );
      await settle(tester);

      expect(find.text(report.message), findsOneWidget);
      expect(find.textContaining('instead of 0:00'), findsNothing);
      expect(find.byType(TrimProgress), findsNothing);
      expect(find.text('Save Clip'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  }

  // From Save Clip until the job ends, the bar shows the trim's progress
  // where Save Clip was, so a second trim of the same cut cannot be sent
  // behind the first.
  testWidgets('a running trim shows its progress and cannot be sent twice', (
    tester,
  ) async {
    await pumpViewer(tester);
    await setHandles(tester, requested, requestedEnd);
    await saveClip(tester);

    expect(find.byType(TrimProgress), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Save Clip'), findsNothing);
    expect(requests, hasLength(1));

    answer.complete(queued());
    await settle(tester);
    expect(find.byType(TrimProgress), findsOneWidget);
    expect(find.text('Save Clip'), findsNothing);
    expect(requests, hasLength(1));

    await tester.pumpWidget(const SizedBox());
  });

  // #3426: Cancel reaches the job, and a canceled trim claims no clip.
  testWidgets('Cancel cancels the job and claims no clip', (tester) async {
    await pumpViewer(tester);
    await setHandles(tester, requested, requestedEnd);
    await saveClip(tester);
    answer.complete(queued());
    await settle(tester);
    emit('job_progress', trimJob('running', progress: 0.3));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('trim_progress_cancel')));
    await settle(tester);

    expect(canceled, [7]);
    expect(find.byType(TrimProgress), findsNothing);
    expect(find.textContaining('Clip saved'), findsNothing);
    expect(find.byKey(const ValueKey('video_viewer_more')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a refused trim keeps the bar open and claims no clip', (
    tester,
  ) async {
    await pumpViewer(tester);
    await setHandles(tester, requested, requestedEnd);
    await saveClip(tester);

    answer.complete(http.Response(jsonEncode({'error': 'boom'}), 500));
    await settle(tester);

    expect(find.textContaining('Clip saved'), findsNothing);
    expect(find.byType(TrimProgress), findsNothing);
    expect(find.text('Save Clip'), findsOneWidget);
    expect(
      find.text(Errors.trim(const ApiException(500, 'Failed to trim video'))),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
  });

  // The trim goes on without the viewer: an answer that arrives after it
  // closed must not touch the closed page.
  testWidgets('a trim that answers after the viewer closed is ignored', (
    tester,
  ) async {
    await pumpViewer(tester);
    await setHandles(tester, requested, requestedEnd);
    await saveClip(tester);

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    answer.complete(queued());
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.textContaining('Clip saved'), findsNothing);
  });
}
