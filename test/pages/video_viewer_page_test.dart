import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/up_next_episode.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';

/// #2002: a video opened straight from its URL on web showed its first frame
/// and then buffered forever. The page called play() with no user gesture
/// behind it, the browser rejected it, and the controller went erroneous:
/// the progress bar spun indeterminately and play did nothing.
void main() {
  final url = Uri.parse('http://quark.test$apiBasePath/files/download?token=t');

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(home: page));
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

  testWidgets('a watched video offers Mark as unwatched, which calls through', (
    tester,
  ) async {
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

    await tester.tap(find.byKey(const ValueKey('video_viewer_mark_unwatched')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(watchedCalls, [false]);

    await tester.tap(find.byKey(const ValueKey('video_viewer_more')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.byKey(const ValueKey('video_viewer_mark_watched')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
  });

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
}
