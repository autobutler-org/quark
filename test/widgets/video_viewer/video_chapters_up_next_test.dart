import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/up_next_controller.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/models/up_next_episode.dart';
import 'package:quark/widgets/video_viewer/video_surface_with_controls.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../../support/fake_video_player_platform.dart';

/// #4711: a video with a chapter file beside it marks its chapters on the
/// seek bar and jumps to one from the chapter list; an episode offers the
/// next one over its last ten seconds.
void main() {
  late VideoPlayerController controller;
  const chapters = [
    ChapterItem(start: Duration.zero, title: 'Opening'),
    ChapterItem(start: Duration(seconds: 30), title: 'The Heist'),
  ];
  const next = UpNextEpisode(
    relPath: 'TV/Show/Show S01E03.mkv',
    name: 'Show S01E03.mkv',
    show: 'Show',
    season: 1,
    number: 3,
    title: 'The Return',
  );
  final card = find.byKey(const ValueKey('video_up_next_card'));
  final chaptersButton = find.byKey(const ValueKey('video_chapters_button'));

  setUp(() {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
      duration: const Duration(minutes: 1),
    );
  });

  Future<void> pumpSurface(
    WidgetTester tester, {
    List<ChapterItem> found = chapters,
    UpNextController? upNext,
    VoidCallback? onPlayNext,
  }) async {
    final chapterController = VideoChaptersController(
      relPath: 'Films/Heist.mkv',
      load: (_, {serial}) async => found,
    );
    controller = VideoPlayerController.networkUrl(
      Uri.parse('https://quark.local/Heist.mkv'),
    );
    await tester.runAsync(controller.initialize);
    await tester.runAsync(chapterController.load);
    if (upNext != null) await tester.runAsync(upNext.load);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSurfaceWithControls(
            controller: controller,
            isFullscreen: false,
            onToggleFullscreen: () {},
            chapters: chapterController,
            upNext: upNext,
            onPlayNext: onPlayNext,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> seek(WidgetTester tester, int seconds) async {
    await tester.runAsync(() => controller.seekTo(Duration(seconds: seconds)));
    await tester.pump();
  }

  UpNextController upNext() => UpNextController(
    relPath: 'TV/Show/Show S01E02.mkv',
    load: (_, {serial}) async => next,
  );

  tearDown(() async => controller.dispose());

  testWidgets('marks the chapters and jumps to one from the list', (
    tester,
  ) async {
    await pumpSurface(tester);
    expect(find.byKey(const ValueKey('chapter_markers')), findsOneWidget);

    await tester.tap(chaptersButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('video_chapter_list')), findsOneWidget);
    expect(find.text('The Heist'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('chapter_list_tile_1')));
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pumpAndSettle();
    expect(controller.value.position, const Duration(seconds: 30));
    expect(find.byKey(const ValueKey('video_chapter_list')), findsNothing);
  });

  testWidgets('a video without chapters has no markers or button', (
    tester,
  ) async {
    await pumpSurface(tester, found: const []);
    expect(find.byKey(const ValueKey('chapter_markers')), findsNothing);
    expect(chaptersButton, findsNothing);
  });

  testWidgets('the next episode counts down over the last ten seconds', (
    tester,
  ) async {
    var played = 0;
    await pumpSurface(tester, upNext: upNext(), onPlayNext: () => played++);
    await seek(tester, 40);
    expect(card, findsNothing);

    await seek(tester, 54);
    expect(card, findsOneWidget);
    expect(find.text('Show · S1 · E3'), findsOneWidget);
    expect(find.text('The Return'), findsOneWidget);
    expect(find.text('Playing in 6 s'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('up_next_play_now')));
    expect(played, 1);
  });

  testWidgets('Cancel keeps this video and hides the card', (tester) async {
    final controllerUpNext = upNext();
    await pumpSurface(tester, upNext: controllerUpNext, onPlayNext: () {});
    await seek(tester, 55);
    await tester.tap(find.byKey(const ValueKey('up_next_cancel')));
    await tester.pump();
    expect(card, findsNothing);
    expect(controllerUpNext.claim(), null);
  });
}
