import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/live_photo_controller.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';

/// #4158: a Live Photo's motion plays once and returns to the still.
void main() {
  final url = Uri.parse('https://quark.test/media/IMG_0001.MOV');

  FakeVideoPlayerPlatform install({
    bool failInit = false,
    Size size = const Size(1440, 1080),
  }) {
    final platform = FakeVideoPlayerPlatform(
      failInit: failInit,
      size: size,
      duration: const Duration(seconds: 3),
    );
    VideoPlayerPlatform.instance = platform;
    return platform;
  }

  testWidgets('loads the motion without looping', (tester) async {
    final platform = install();
    final live = LivePhotoController();
    addTearDown(live.dispose);

    final loading = live.load(url);
    expect(live.status, LiveMotionStatus.loading);
    await loading;

    expect(live.status, LiveMotionStatus.ready);
    expect(platform.looping, isFalse);
    expect(live.playing, isFalse);
    expect(platform.playCalls, 0);
  });

  testWidgets('plays once from the start with sound, then settles', (
    tester,
  ) async {
    final platform = install();
    final live = LivePhotoController();
    addTearDown(live.dispose);
    await live.load(url);

    await live.play();
    expect(live.playing, isTrue);
    expect(platform.playCalls, 1);
    expect(platform.seeks.last, Duration.zero);
    expect(platform.volumes.last, 1);

    platform.complete();
    await tester.pump();
    expect(live.playing, isFalse, reason: 'back on the still');
    expect(platform.playCalls, 1, reason: 'it never loops');
  });

  testWidgets('stopping early pauses and returns to the still', (tester) async {
    final platform = install();
    final live = LivePhotoController();
    addTearDown(live.dispose);
    await live.load(url);
    await live.play();
    final pausesBefore = platform.pauseCalls;

    live.stop();
    await tester.pump();

    expect(live.playing, isFalse);
    expect(platform.pauseCalls, pausesBefore + 1);
  });

  testWidgets('a stop that lands while play is still seeking cancels it', (
    tester,
  ) async {
    final platform = install();
    final live = LivePhotoController();
    addTearDown(live.dispose);
    await live.load(url);

    final play = live.play();
    live.stop();
    await play;

    expect(live.playing, isFalse);
    expect(platform.playCalls, 0);
  });

  testWidgets('the hint plays the muted tail once', (tester) async {
    final platform = install();
    final live = LivePhotoController();
    addTearDown(live.dispose);
    await live.load(url, hint: true);
    expect(live.hintPending, isTrue);

    await live.playHint();
    expect(live.hintPending, isFalse);
    expect(live.playing, isTrue);
    expect(platform.seeks.last, const Duration(milliseconds: 2250));
    expect(platform.volumes.last, 0);

    platform.complete();
    await tester.pump();
    expect(live.playing, isFalse);

    await live.play();
    expect(platform.volumes.last, 1, reason: 'a press and hold has its sound');
    expect(platform.seeks.last, Duration.zero);
    live.stop();
  });

  testWidgets('a skipped hint never plays', (tester) async {
    final platform = install();
    final live = LivePhotoController();
    addTearDown(live.dispose);
    await live.load(url, hint: true);

    live.skipHint();

    expect(live.hintPending, isFalse);
    expect(platform.playCalls, 0);
  });

  testWidgets('a motion that fails to load is unplayable', (tester) async {
    final platform = install(failInit: true);
    final live = LivePhotoController();
    addTearDown(live.dispose);

    await live.load(url, hint: true);
    expect(live.status, LiveMotionStatus.unplayable);
    expect(live.hintPending, isFalse);

    await live.play();
    expect(live.playing, isFalse);
    expect(platform.playCalls, 0);
  });

  testWidgets('a motion with sound but no picture is unplayable', (
    tester,
  ) async {
    install(size: Size.zero);
    final live = LivePhotoController();
    addTearDown(live.dispose);

    await live.load(url);

    expect(live.status, LiveMotionStatus.unplayable);
  });

  testWidgets('clearing drops the motion', (tester) async {
    install();
    final live = LivePhotoController();
    addTearDown(live.dispose);
    await live.load(url);
    await live.play();

    live.clear();

    expect(live.status, LiveMotionStatus.none);
    expect(live.playing, isFalse);
    expect(live.player, isNull);
  });
}
