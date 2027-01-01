// cspell:words hevc prores unopenable
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/trim_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/transcode_format.dart';
import 'package:quark/models/up_next_episode.dart';
import 'package:quark/models/video_edit_state.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/jobs/job_finish_announcer.dart';
import 'package:quark/widgets/video_viewer/inline_video_player.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_video_player_platform.dart';
import '../support/pump.dart';

/// How the fake player answers [VideoViewerPage] for one file.
class _Outcome {
  const _Outcome.ready()
    : duration = const Duration(seconds: 10),
      size = const Size(640, 360),
      failInitialize = false,
      errorOnPlay = false;

  /// The browser rejects the file before a player exists.
  const _Outcome.unopenable()
    : duration = Duration.zero,
      size = Size.zero,
      failInitialize = true,
      errorOnPlay = false;

  /// The browser reports a player with no decoded picture.
  const _Outcome.noPicture({this.duration = const Duration(seconds: 2)})
    : size = Size.zero,
      failInitialize = false,
      errorOnPlay = false;

  /// The browser reports a real picture, then a decode error on play.
  const _Outcome.errorOnPlay()
    : duration = const Duration(seconds: 2),
      size = const Size(640, 360),
      failInitialize = false,
      errorOnPlay = true;

  final Duration duration;
  final Size size;
  final bool failInitialize;
  final bool errorOnPlay;
}

/// One file the viewer must not leave the user with a dead action or a black
/// player (#3429).
class _Clip {
  const _Clip({
    required this.fileName,
    required this.outcome,
    required this.playbackMessage,
    this.forbidsCodecWord = false,
    this.expectsDownload = false,
    this.autoplay = false,
  });

  final String fileName;
  final _Outcome outcome;
  final String playbackMessage;
  final bool forbidsCodecWord;
  final bool expectsDownload;
  final bool autoplay;
}

/// The sparse-GOP fixture the Go trim tests cut (`h264-gop72.mp4`): four
/// seconds with keyframes at 0 and 3 seconds only.
const _trimVideoLength = Duration(seconds: 4);

void main() {
  late VideoPlayerPlatform originalPlatform;

  setUp(() => originalPlatform = VideoPlayerPlatform.instance);
  tearDown(() => VideoPlayerPlatform.instance = originalPlatform);

  group('action availability', () {
    Future<PlaybackPosition> noPosition(
      String relPath, {
      String? serial,
      Duration? position,
      Duration? duration,
      bool? watched,
    }) async => const PlaybackPosition();

    Future<void> pumpClip(
      WidgetTester tester,
      _Clip clip, {
      TrimVideoFn? trimVideo,
      JobsController? jobs,
    }) async {
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
        duration: clip.outcome.duration,
        size: clip.outcome.size,
        failInit: clip.outcome.failInitialize,
        playError: clip.outcome.errorOnPlay
            ? PlatformException(
                code: 'MEDIA_ERR_DECODE',
                message: 'An error occurred while trying to decode the video',
              )
            : null,
      );
      await pumpApp(
        tester,
        VideoViewerPage(
          url: Uri.http('quark.test', '$apiBasePath/files/download', {
            'filePath': 'Movies/${clip.fileName}',
            'serial': 'USB1',
          }),
          name: clip.fileName,
          canAutoplay: () => clip.autoplay,
          loadPlayback: (relPath, {serial}) => noPosition(relPath),
          savePlayback:
              (relPath, {serial, required position, required duration}) =>
                  noPosition(relPath),
          setPlaybackWatched: (relPath, {serial, required watched}) =>
              noPosition(relPath, watched: watched),
          loadTranscodeFormats: (relPath, {serial}) async =>
              const <TranscodeFormat>[],
          transcodeVideo: (relPath, {serial, required format}) async => 0,
          trimVideo:
              trimVideo ??
              (relPath, {serial, required startMs, required endMs}) async => 0,
          jobs: jobs,
        ),
      );
      // Bounded pumps: a playing progress bar never settles.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
      // The menu fades its items in; a second pump lands them where a tap hits.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    /// MenuItemButton runs its action after the frame that closed the menu, and
    /// that action's setState shows up on the frame after that.
    Future<void> tapMenuItem(WidgetTester tester, Key key) async {
      await openMenu(tester);
      await tester.tap(find.byKey(key));
      await tester.pump();
      await tester.pump();
    }

    /// A snack bar stays up for seconds and queues the next one behind it, so a
    /// later action's message is invisible until this one is gone.
    void clearSnackBars(WidgetTester tester) {
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold)),
      ).removeCurrentSnackBar();
    }

    testWidgets('a playable clip opens the trim bar', (tester) async {
      await pumpClip(
        tester,
        const _Clip(
          fileName: 'clip.mp4',
          outcome: _Outcome.ready(),
          playbackMessage: '',
        ),
      );

      expect(find.byType(VideoPlayer), findsOneWidget);
      expect(find.text(Errors.unsupportedVideoCodec), findsNothing);
      expect(find.text('Save Clip'), findsNothing);

      await tapMenuItem(tester, const ValueKey('video_viewer_trim'));

      expect(find.text('Save Clip'), findsOneWidget);
      expect(find.text(Errors.trimUnavailable), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    // #3426: a saved clip is a job, so the bar shows how far it has got and
    // offers a Cancel that reaches it.
    testWidgets("Save Clip shows the job's progress and Cancel stops it", (
      tester,
    ) async {
      final events = StreamController<FileEvent>.broadcast();
      final canceled = <int>[];
      Map<String, dynamic> job(String status, double progress) => {
        'id': 7,
        'kind': JobKinds.videoTrim,
        'name': 'Trim clip.mp4',
        'params': {'relPath': 'Movies/clip.mp4', 'serial': 'USB1'},
        'status': status,
        'progress': progress,
      };
      final jobs = JobsController(
        listJobs: ({required kinds}) async => const [],
        cancelJob: (id) async {
          canceled.add(id);
          return Job.fromJson(job('canceled', 0.5));
        },
        retryJob: (_) async {},
        events: () => events.stream,
        session: () => ValueNotifier('token'),
      )..start();
      addTearDown(() async {
        jobs.dispose();
        await events.close();
      });
      final trims = <String>[];
      await pumpClip(
        tester,
        const _Clip(
          fileName: 'clip.mp4',
          outcome: _Outcome.ready(),
          playbackMessage: '',
        ),
        trimVideo: (relPath, {serial, required startMs, required endMs}) async {
          trims.add('$relPath $serial $startMs-$endMs');
          return 7;
        },
        jobs: jobs,
      );

      await tapMenuItem(tester, const ValueKey('video_viewer_trim'));
      await tester.tap(find.text('Save Clip'));
      await tester.pump();
      await tester.pump();

      expect(trims, ['Movies/clip.mp4 USB1 0-10000']);
      expect(find.byType(TrimProgress), findsOneWidget);
      expect(find.text('Save Clip'), findsNothing);
      expect(find.byKey(const ValueKey('video_viewer_more')), findsNothing);

      events.add(
        FileEvent(kind: 'job_progress', path: '', data: job('running', 0.5)),
      );
      await tester.pump();
      expect(find.text('50%'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('trim_progress_cancel')));
      await tester.pump();
      await tester.pump();

      expect(canceled, [7]);
      expect(find.byType(TrimProgress), findsNothing);
      expect(find.byKey(const ValueKey('video_viewer_more')), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    // #3424: a TS file the player opens still can't be cut on the Quark, so
    // Trim says why instead of opening a bar whose Save Clip is refused.
    testWidgets('a playable TS clip explains it cannot be trimmed', (
      tester,
    ) async {
      await pumpClip(
        tester,
        const _Clip(
          fileName: 'h264-aac.ts',
          outcome: _Outcome.ready(),
          playbackMessage: '',
        ),
      );

      expect(find.byType(VideoPlayer), findsOneWidget);

      await tapMenuItem(tester, const ValueKey('video_viewer_trim'));

      expect(find.text(Errors.cantTrimContainer('.TS')), findsOneWidget);
      expect(find.text('Save Clip'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    final unplayable = <_Clip>[
      _Clip(
        fileName: 'clip.avi',
        outcome: const _Outcome.unopenable(),
        playbackMessage: Errors.unsupportedVideoFormat('.AVI'),
        expectsDownload: true,
      ),
      // #6089: old home-video formats that used to fall to the codec or
      // generic sentence name their format and offer Download.
      for (final name in ['home.wmv', 'home.asf', 'dvd.mpg', 'dvd.mpeg'])
        _Clip(
          fileName: name,
          outcome: const _Outcome.unopenable(),
          playbackMessage: Errors.unsupportedVideoFormat(
            fileExtension(name).toUpperCase(),
          ),
          expectsDownload: true,
        ),
      // A 3G2 the player opens with no picture is its format, not its codec.
      _Clip(
        fileName: 'phone.3g2',
        outcome: const _Outcome.noPicture(),
        playbackMessage: Errors.unsupportedVideoFormat('.3G2'),
        expectsDownload: true,
      ),
      _Clip(
        fileName: 'clip.ts',
        outcome: const _Outcome.unopenable(),
        playbackMessage: Errors.unsupportedVideoContainer('.TS'),
        forbidsCodecWord: true,
        expectsDownload: true,
      ),
      const _Clip(
        fileName: 'truncated.mp4',
        outcome: _Outcome.unopenable(),
        playbackMessage: Errors.unplayableMedia,
      ),
      const _Clip(
        fileName: 'notes.txt',
        outcome: _Outcome.unopenable(),
        playbackMessage: Errors.unplayableMedia,
      ),
      _Clip(
        fileName: 'prores.mov',
        outcome: const _Outcome.noPicture(duration: Duration.zero),
        playbackMessage: Errors.unsupportedVideoCodec,
        expectsDownload: true,
      ),
      const _Clip(
        fileName: 'hevc.mov',
        outcome: _Outcome.noPicture(),
        playbackMessage: Errors.unsupportedVideoCodec,
        expectsDownload: true,
      ),
    ];

    for (final clip in unplayable) {
      testWidgets('${clip.fileName} never leaves an action doing nothing', (
        tester,
      ) async {
        await pumpClip(tester, clip);

        expect(find.text(clip.playbackMessage), findsOneWidget);
        expect(find.byType(VideoPlayer), findsNothing);
        expect(find.byIcon(QuarkIcons.play_arrow), findsNothing);
        expect(find.textContaining('0:00 /'), findsNothing);
        if (clip.expectsDownload) {
          expect(find.text('Download'), findsOneWidget);
        }
        if (clip.forbidsCodecWord) {
          expect(clip.playbackMessage.toLowerCase(), isNot(contains('codec')));
          expect(find.text(Errors.unplayableMedia), findsNothing);
        }

        // A TS file is refused for its container before playback is asked.
        final trimMessage = clip.fileName.endsWith('.ts')
            ? Errors.cantTrimContainer('.TS')
            : Errors.trimUnavailable;
        expect(find.text(trimMessage), findsNothing);
        await tapMenuItem(tester, const ValueKey('video_viewer_trim'));
        expect(find.text(trimMessage), findsOneWidget);
        expect(find.text('Save Clip'), findsNothing);
        clearSnackBars(tester);
        await tester.pump();

        expect(find.text(Errors.saveFrameUnavailable), findsNothing);
        await tapMenuItem(tester, const ValueKey('video_viewer_save_frame'));
        expect(find.text(Errors.saveFrameUnavailable), findsOneWidget);

        await tapMenuItem(tester, const ValueKey('video_viewer_convert'));
        await tester.pump();
        expect(find.text('Convert video'), findsOneWidget);
        expect(find.textContaining('nothing to convert it to'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      });
    }

    // #3728: Download says it downloaded, as the other viewers do (#3160).
    testWidgets('Download reports the saved video', (tester) async {
      final saves = <(String, String?, String?)>[];
      saveViewedFile = (path, {serial, fileName, strip}) async {
        saves.add((path, serial, fileName));
        return (savedAt: '/home/me/$fileName', locationKept: false);
      };
      addTearDown(() => saveViewedFile = FilesService.saveFile);
      await pumpClip(
        tester,
        _Clip(
          fileName: 'clip.avi',
          outcome: const _Outcome.unopenable(),
          playbackMessage: Errors.unsupportedVideoFormat('.AVI'),
          expectsDownload: true,
        ),
      );

      await tester.tap(find.text('Download'));
      await tester.pump();
      await tester.pump();

      expect(saves, [('Movies/clip.avi', 'USB1', 'clip.avi')]);
      expect(find.text('Downloaded clip.avi'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a decode error after play replaces the player', (
      tester,
    ) async {
      await pumpClip(
        tester,
        const _Clip(
          fileName: 'hevc.mov',
          outcome: _Outcome.errorOnPlay(),
          playbackMessage: Errors.unsupportedVideoCodec,
          expectsDownload: true,
          autoplay: true,
        ),
      );

      expect(find.text(Errors.unsupportedVideoCodec), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
      expect(find.byType(VideoPlayer), findsNothing);
      expect(find.textContaining('0:00 /'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  });

  group('edit', () {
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
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
        duration: const Duration(seconds: 4),
        size: const Size(160, 90),
      );
      String? savedMode;
      int? savedDelta;
      VideoPlaybackEdits? savedEdits;

      await pumpApp(
        tester,
        VideoViewerPage(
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

    testWidgets(
      'Revert to original shows when saved edits exist and confirms',
      (tester) async {
        VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
          duration: const Duration(seconds: 4),
          size: const Size(160, 90),
        );
        var reverted = 0;

        await pumpApp(
          tester,
          VideoViewerPage(
            url: Uri.http('quark.test', '$apiBasePath/files/download', {
              'filePath': 'Movies/clip.mp4',
            }),
            name: 'clip.mp4',
            canAutoplay: () => false,
            loadPlayback: (relPath, {serial}) async => const PlaybackPosition(),
            savePlayback:
                (
                  relPath, {
                  serial,
                  required position,
                  required duration,
                }) async => const PlaybackPosition(),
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
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey('video_viewer_revert')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('video_viewer_revert')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(
          find.byKey(const ValueKey('video_edit_revert_confirm')),
        );
        await tester.pump();
        await tester.pump();

        expect(reverted, 1);
      },
    );
  });

  // #2002: a video opened straight from its URL on web showed its first frame
  // and then buffered forever. The page called play() with no user gesture
  // behind it, the browser rejected it, and the controller went erroneous:
  // the progress bar spun indeterminately and play did nothing.
  group('playback and watched', () {
    final url = Uri.parse(
      'http://quark.test$apiBasePath/files/download?token=t',
    );

    Future<void> pumpPage(WidgetTester tester, Widget page) async {
      await pumpApp(tester, page, brightness: Brightness.light);
      // Bounded pumps: the progress bar animates, so pumpAndSettle never ends.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    final indeterminateBar = find.byWidgetPredicate(
      (w) => w is LinearProgressIndicator && w.value == null,
    );

    testWidgets('without a user gesture, stays paused and playable', (
      tester,
    ) async {
      final platform = FakeVideoPlayerPlatform(rejectPlay: true);
      VideoPlayerPlatform.instance = platform;

      await pumpPage(
        tester,
        VideoViewerPage(url: url, name: 'clip.mp4', canAutoplay: () => false),
      );

      expect(platform.playCalls, 0);
      expect(indeterminateBar, findsNothing);

      await tester.tap(find.byIcon(QuarkIcons.play_arrow));
      await tester.pump(const Duration(milliseconds: 50));
      expect(platform.playCalls, 1);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('after a user gesture, starts playing', (tester) async {
      final platform = FakeVideoPlayerPlatform();
      VideoPlayerPlatform.instance = platform;

      await pumpPage(
        tester,
        VideoViewerPage(url: url, name: 'clip.mp4', canAutoplay: () => true),
      );

      expect(platform.playCalls, 1);
      expect(indeterminateBar, findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    final fileUrl = Uri.http('quark.test', '$apiBasePath/files/download', {
      'filePath': 'Movies/clip.mp4',
      'serial': 'USB1',
    });

    Future<PlaybackPosition> noSave(
      String relPath, {
      String? serial,
      required Duration position,
      required Duration duration,
    }) async => const PlaybackPosition();

    testWidgets('opening a video with a stored position seeks there', (
      tester,
    ) async {
      final platform = FakeVideoPlayerPlatform();
      VideoPlayerPlatform.instance = platform;
      final loaded = <(String, String?)>[];

      await pumpPage(
        tester,
        VideoViewerPage(
          url: fileUrl,
          name: 'clip.mp4',
          canAutoplay: () => true,
          loadPlayback: (relPath, {serial}) async {
            loaded.add((relPath, serial));
            return const PlaybackPosition(
              position: Duration(seconds: 4),
              duration: Duration(seconds: 10),
            );
          },
          savePlayback: noSave,
          setPlaybackWatched: (relPath, {serial, required watched}) async =>
              PlaybackPosition(watched: watched),
        ),
      );

      expect(loaded, [('Movies/clip.mp4', 'USB1')]);
      expect(platform.seeks, [const Duration(seconds: 4)]);
      expect(platform.playCalls, 1);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'a watched video offers Mark as unwatched, which calls through',
      (tester) async {
        final platform = FakeVideoPlayerPlatform();
        VideoPlayerPlatform.instance = platform;
        final watchedCalls = <bool>[];

        await pumpPage(
          tester,
          VideoViewerPage(
            url: fileUrl,
            name: 'clip.mp4',
            canAutoplay: () => false,
            loadPlayback: (relPath, {serial}) async => const PlaybackPosition(
              position: Duration(seconds: 4),
              duration: Duration(seconds: 10),
              watched: true,
            ),
            savePlayback: noSave,
            setPlaybackWatched: (relPath, {serial, required watched}) async {
              watchedCalls.add(watched);
              return PlaybackPosition(watched: watched);
            },
          ),
        );

        expect(platform.seeks, isEmpty, reason: 'a watched video starts over');

        await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Mark as unwatched'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('video_viewer_mark_unwatched')),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(watchedCalls, [false]);

        await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(const ValueKey('video_viewer_mark_watched')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('a URL that names no file has no watched item and no calls', (
      tester,
    ) async {
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
      var calls = 0;

      await pumpPage(
        tester,
        VideoViewerPage(
          url: url,
          name: 'clip.mp4',
          canAutoplay: () => false,
          loadPlayback: (relPath, {serial}) async {
            calls++;
            return const PlaybackPosition();
          },
        ),
      );

      await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Save frame'), findsOneWidget);
      expect(find.text('Mark as watched'), findsNothing);
      expect(calls, 0);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('#4711: an episode that ends plays the next one, once', (
      tester,
    ) async {
      final platform = FakeVideoPlayerPlatform(
        duration: const Duration(minutes: 20),
      );
      VideoPlayerPlatform.instance = platform;
      const next = UpNextEpisode(
        relPath: 'Movies/clip 2.mp4',
        name: 'clip 2.mp4',
        deviceSerial: 'USB1',
      );
      final asked = <(String, String?)>[];
      final played = <UpNextEpisode>[];

      await pumpPage(
        tester,
        VideoViewerPage(
          url: fileUrl,
          name: 'clip.mp4',
          canAutoplay: () => true,
          loadPlayback: (relPath, {serial}) async => const PlaybackPosition(),
          savePlayback: noSave,
          setPlaybackWatched: (relPath, {serial, required watched}) async =>
              PlaybackPosition(watched: watched),
          loadChapters: (relPath, {serial}) async => const [],
          loadNextEpisode: (relPath, {serial}) async {
            asked.add((relPath, serial));
            return next;
          },
          onPlayNext: played.add,
        ),
      );
      expect(asked, [('Movies/clip.mp4', 'USB1')]);
      expect(played, isEmpty);

      platform.complete();
      await tester.pump(const Duration(milliseconds: 50));
      expect(played, [next]);

      platform.complete();
      await tester.pump(const Duration(milliseconds: 50));
      expect(played, hasLength(1));

      await tester.pumpWidget(const SizedBox());
    });

    // #4737: a version preview plays, and offers nothing that writes beside
    // the live file, even when its URL names one.
    testWidgets('read-only plays with no actions and no playback calls', (
      tester,
    ) async {
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
      var calls = 0;

      await pumpPage(
        tester,
        VideoViewerPage(
          url: Uri.parse(
            'http://quark.test$apiBasePath/files/download?filePath=a.mp4&token=t',
          ),
          name: 'clip.mp4',
          canAutoplay: () => false,
          readOnly: true,
          loadPlayback: (relPath, {serial}) async {
            calls++;
            return const PlaybackPosition();
          },
          createSubtitles: (relPath, serial) {
            calls++;
            throw StateError('a read-only player loads no subtitles');
          },
        ),
      );

      expect(find.byKey(const ValueKey('video_viewer_more')), findsNothing);
      expect(find.text('Save frame'), findsNothing);
      expect(find.text('Trim clip'), findsNothing);
      expect(calls, 0);

      await tester.pumpWidget(const SizedBox());
    });
  });

  // Drives Save Clip on the video viewer against a fake Quark, so the start
  // the trim job reports reaches the confirmation through the real service,
  // job model, controller and the app's job announcer: the last hops #3430
  // says can lose it.
  group('trim', () {
    useFakeQuark();

    late List<Map<String, dynamic>> bodyRequests;
    late Completer<http.Response> answer;
    late StreamController<FileEvent> events;
    late List<Job> served;
    late List<int> canceled;
    late JobsController jobs;

    setUp(() {
      bodyRequests = [];
      served = [];
      canceled = [];
      // The answer is made per request, inside the widget test's fake clock:
      // one made here would complete on the real microtask queue, which a pump
      // never drains.
      answerWith((request) {
        bodyRequests.add(jsonDecode(request.body) as Map<String, dynamic>);
        answer = Completer<http.Response>();
        return answer.future;
      });
      events = StreamController<FileEvent>.broadcast();
    });

    tearDown(() async {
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
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
        duration: _trimVideoLength,
        size: const Size(128, 72),
      );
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
      await pumpApp(
        tester,
        JobFinishAnnouncer(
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
        scaffoldMessengerKey: messenger,
        brightness: Brightness.light,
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
      final total = _trimVideoLength.inMilliseconds;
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

        expect(bodyRequests, [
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
      expect(bodyRequests, hasLength(1));

      answer.complete(queued());
      await settle(tester);
      expect(find.byType(TrimProgress), findsOneWidget);
      expect(find.text('Save Clip'), findsNothing);
      expect(bodyRequests, hasLength(1));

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

      await pumpApp(tester, const SizedBox(), scaffold: true);
      answer.complete(queued());
      await settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Clip saved'), findsNothing);
    });
  });
}
