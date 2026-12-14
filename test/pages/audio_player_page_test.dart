import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/pages/audio_player_page.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';

/// #2002, audio side: opened straight from its URL on web, the page called
/// play() with no user gesture behind it. The browser rejected it, the
/// controller went erroneous, and the play button did nothing from then on.
void main() {
  final url = Uri.parse('http://quark.test/api/v0/files/download?token=t');

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(home: page));
    // Bounded pumps: the progress bar animates, so pumpAndSettle never ends.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('without a user gesture, stays paused and playable', (
    tester,
  ) async {
    final platform = FakeVideoPlayerPlatform(rejectPlay: true);
    VideoPlayerPlatform.instance = platform;

    await pumpPage(
      tester,
      AudioPlayerPage(url: url, name: 'song.mp3', canAutoplay: () => false),
    );

    expect(platform.playCalls, 0);

    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump(const Duration(milliseconds: 50));
    expect(platform.playCalls, 1);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after a user gesture, starts playing', (tester) async {
    final platform = FakeVideoPlayerPlatform();
    VideoPlayerPlatform.instance = platform;

    await pumpPage(
      tester,
      AudioPlayerPage(url: url, name: 'song.mp3', canAutoplay: () => true),
    );

    expect(platform.playCalls, 1);

    await tester.pumpWidget(const SizedBox());
  });

  // #3728: Download says it downloaded, as the other viewers do (#3160).
  testWidgets('Download reports the saved file', (tester) async {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
    final saves = <(String, String?, String?)>[];
    saveViewedFile = (path, {serial, fileName, strip}) async {
      saves.add((path, serial, fileName));
      return (savedAt: '/home/me/$fileName', locationKept: false);
    };
    addTearDown(() => saveViewedFile = FilesService.saveFile);

    await pumpPage(
      tester,
      AudioPlayerPage(
        url: Uri.http('quark.test', '/api/v0/files/download', {
          'filePath': 'Music/song.mp3',
          'serial': 'USB1',
        }),
        name: 'song.mp3',
        canAutoplay: () => false,
        nowPlayingReporter: (serial, relPath) => NowPlayingReporter(
          serial: serial,
          relPath: relPath,
          report:
              ({
                required serial,
                required relPath,
                required positionMs,
                required durationMs,
                required paused,
              }) async {},
          clear: () async {},
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('audio_player_download')));
    await tester.pump();
    await tester.pump();

    expect(saves, [('Music/song.mp3', 'USB1', 'song.mp3')]);
    expect(find.text('Downloaded song.mp3'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // #4720: the player tells the Quark what it plays, for a photo frame, and
  // that it stopped when it closes.
  testWidgets('reports the track it plays, and clears it on close', (
    tester,
  ) async {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
    final reports = <(String?, String, bool)>[];
    var cleared = 0;

    await pumpPage(
      tester,
      AudioPlayerPage(
        url: Uri.http('quark.test', '/api/v0/files/download', {
          'filePath': 'Music/song.mp3',
          'serial': 'USB1',
        }),
        name: 'song.mp3',
        canAutoplay: () => true,
        nowPlayingReporter: (serial, relPath) => NowPlayingReporter(
          serial: serial,
          relPath: relPath,
          report:
              ({
                required serial,
                required relPath,
                required positionMs,
                required durationMs,
                required paused,
              }) async => reports.add((serial, relPath, paused)),
          clear: () async => cleared++,
        ),
      ),
    );

    expect(reports, contains(('USB1', 'Music/song.mp3', false)));

    await tester.pumpWidget(const SizedBox());
    expect(cleared, 1);
  });
}
