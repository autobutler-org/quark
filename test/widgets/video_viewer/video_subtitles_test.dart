// cspell:ignore WEBVTT

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/subtitle_controller.dart';
import 'package:quark/models/subtitle_preferences.dart';
import 'package:quark/models/subtitle_track.dart';
import 'package:quark/utils/subtitle_parser.dart';
import 'package:quark/widgets/video_viewer/video_surface_with_controls.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../../support/fake_video_player_platform.dart';

/// #4710: a video with Movie.en.srt beside it offers English in the subtitle
/// sheet, shows its cues in time over the picture, and saves the choice.
void main() {
  late VideoPlayerController controller;
  const english = SubtitleTrack(
    relPath: 'Films/Movie.en.srt',
    name: 'Movie.en.srt',
    format: 'srt',
    language: 'en',
  );
  const srt =
      '1\n00:00:02,000 --> 00:00:04,000\nThe keys are on the hook.\n\n'
      '2\n00:00:10,000 --> 00:00:12,000\n<i>Later</i>\n';
  final saved = <SubtitlePreferences>[];
  final text = find.byKey(const ValueKey('subtitle_overlay_text'));

  setUp(() {
    saved.clear();
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
      duration: const Duration(minutes: 1),
    );
  });

  SubtitleController subtitles({SubtitlePreferences? remembered}) =>
      SubtitleController(
        relPath: 'Films/Movie.mkv',
        list: (_, {serial}) async => const [english],
        fetchCues: (track, {serial}) async => parseSubtitles(srt, track.format),
        loadPreferences: () async => remembered ?? const SubtitlePreferences(),
        savePreferences: (p) async => saved.add(p),
      );

  Future<SubtitleController> pumpSurface(
    WidgetTester tester, {
    SubtitlePreferences? remembered,
  }) async {
    final subs = subtitles(remembered: remembered);
    controller = VideoPlayerController.networkUrl(
      Uri.parse('https://quark.local/Movie.mkv'),
    );
    await tester.runAsync(controller.initialize);
    await tester.runAsync(subs.load);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSurfaceWithControls(
            controller: controller,
            isFullscreen: false,
            onToggleFullscreen: () {},
            subtitles: subs,
          ),
        ),
      ),
    );
    await tester.pump();
    return subs;
  }

  Future<void> seek(WidgetTester tester, int seconds) async {
    await tester.runAsync(() => controller.seekTo(Duration(seconds: seconds)));
    await tester.pump();
  }

  tearDown(() async => controller.dispose());

  testWidgets('picking English shows its cues in time and saves en', (
    tester,
  ) async {
    final subs = await pumpSurface(tester);
    await seek(tester, 3);
    expect(text, findsNothing, reason: 'subtitles start off');

    await tester.tap(find.byKey(const ValueKey('video_subtitles_button')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('subtitle_track_Films/Movie.en.srt')),
        matching: find.text('English'),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('subtitle_track_Films/Movie.en.srt')),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(subs.selected, english);
    expect(saved.single.language, 'en');

    Navigator.of(tester.element(find.byType(SubtitleSettingsPanel))).pop();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(text).data, 'The keys are on the hook.');

    await seek(tester, 5);
    expect(text, findsNothing);
    await seek(tester, 11);
    expect(tester.widget<Text>(text).data, 'Later');
  });

  testWidgets('a remembered language comes back on its own', (tester) async {
    await pumpSurface(
      tester,
      remembered: const SubtitlePreferences(
        language: 'en',
        appearance: SubtitleAppearance(color: SubtitleColor.yellow),
      ),
    );
    await seek(tester, 2);
    expect(tester.widget<Text>(text).style?.color, SubtitleColor.yellow.color);
  });

  testWidgets('a video with no subtitle controller has no subtitle button', (
    tester,
  ) async {
    controller = VideoPlayerController.networkUrl(
      Uri.parse('https://quark.local/clip.mp4'),
    );
    await tester.runAsync(controller.initialize);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoSurfaceWithControls(
            controller: controller,
            isFullscreen: false,
            onToggleFullscreen: () {},
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('video_subtitles_button')), findsNothing);
  });

  testWidgets(
    'embedded English track shows cues in time and unavailable picture track stays disabled',
    (tester) async {
      const embeddedEn = SubtitleTrack(
        relPath: 'Films/Movie.mkv',
        name: '',
        format: 'vtt',
        language: 'en',
        embedded: true,
        track: 1,
        codec: 'srt',
      );
      const embeddedPgs = SubtitleTrack(
        relPath: 'Films/Movie.mkv',
        name: '',
        format: '',
        language: 'ja',
        embedded: true,
        track: 2,
        codec: 'pgs',
        unavailable: true,
      );
      const vtt =
          'WEBVTT\n\n00:00:02.000 --> 00:00:04.000\nInside the video.\n\n';
      final subs = SubtitleController(
        relPath: 'Films/Movie.mkv',
        list: (_, {serial}) async => const [embeddedEn, embeddedPgs],
        fetchCues: (track, {serial}) async => parseSubtitles(vtt, 'vtt'),
        loadPreferences: () async => const SubtitlePreferences(),
        savePreferences: (p) async => saved.add(p),
      );
      controller = VideoPlayerController.networkUrl(
        Uri.parse('https://quark.local/Movie.mkv'),
      );
      await tester.runAsync(controller.initialize);
      await tester.runAsync(subs.load);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoSurfaceWithControls(
              controller: controller,
              isFullscreen: false,
              onToggleFullscreen: () {},
              subtitles: subs,
            ),
          ),
        ),
      );
      await tester.pump();
      await seek(tester, 3);

      await tester.tap(find.byKey(const ValueKey('video_subtitles_button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('subtitle_track_Films/Movie.mkv#1')),
        findsOneWidget,
      );
      expect(
        find.text(
          "Not available — stored as pictures and can't be shown here.",
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('subtitle_track_Films/Movie.mkv#1')),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(subs.selected, embeddedEn);
      expect(saved.single.language, 'en');

      Navigator.of(tester.element(find.byType(SubtitleSettingsPanel))).pop();
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(text).data, 'Inside the video.');
    },
  );
}
