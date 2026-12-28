import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'fake_video_player_platform.dart';
import 'reset_app_state.dart';

void main() {
  group('a video player disposed in a tear-down', () {
    final platform = FakeVideoPlayerPlatform();
    setUpAll(() => VideoPlayerPlatform.instance = platform);
    tearDownAll(resetAppState);

    testWidgets('plays in one test', (tester) async {
      final player = VideoPlayerController.networkUrl(
        Uri.parse('https://quark.test/media/clip.mp4'),
      );
      addTearDown(() => unawaited(player.dispose()));
      await player.initialize();
    });

    testWidgets('does not hear the app pause in the next one', (tester) async {
      // A player calls this once itself, when it has loaded.
      final before = platform.pauseCalls;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      expect(platform.pauseCalls, before);
    });
  });
}
