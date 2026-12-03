import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/live_photo_controller.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:quark/widgets/image_viewer/live_motion_layer.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../../support/fake_video_player_platform.dart';

/// #4158: the motion fades in over the still, in the still's own rect, and
/// the arrival hint honors reduced motion.
void main() {
  // 64x64 solid PNG: a square still, against a 4:3 motion.
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );
  final url = Uri.parse('https://quark.test/media/IMG_0001.MOV');

  late FakeVideoPlayerPlatform platform;
  late LivePhotoController live;

  setUp(() {
    platform = FakeVideoPlayerPlatform(
      duration: const Duration(seconds: 3),
      size: const Size(1440, 1080),
    );
    VideoPlayerPlatform.instance = platform;
    live = LivePhotoController();
  });

  tearDown(() => live.dispose());

  Future<void> pumpPhoto(
    WidgetTester tester, {
    bool disableAnimations = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: Center(
            child: CurrentPhoto(
              bytes: bytes,
              rotation: const AlwaysStoppedAnimation(0),
              zoomController: TransformationController(),
              zoomedIn: false,
              live: live,
              onDoubleTapDown: (_) {},
              onDoubleTap: () {},
            ),
          ),
        ),
      ),
    );
    // Image.memory decodes on a real async gap.
    for (var i = 0; i < 20 && tester.getSize(find.byType(Image)).isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  double opacity(WidgetTester tester) => tester
      .widget<FadeTransition>(
        find.descendant(
          of: find.byType(LiveMotionLayer),
          matching: find.byType(FadeTransition),
        ),
      )
      .opacity
      .value;

  testWidgets('the motion stays hidden until it plays, then fades in and out', (
    tester,
  ) async {
    await live.load(url);
    await pumpPhoto(tester);
    expect(find.byType(Image), findsOneWidget);
    expect(opacity(tester), 0);

    await live.play();
    await tester.pump();
    await tester.pump(ImageViewerConfig.liveFadeDuration ~/ 2);
    expect(opacity(tester), inExclusiveRange(0, 1), reason: 'a fade, no cut');
    await tester.pumpAndSettle();
    expect(opacity(tester), 1);
    expect(find.byType(Image), findsOneWidget, reason: 'the still stays under');

    live.stop();
    await tester.pump();
    await tester.pump(ImageViewerConfig.liveFadeDuration ~/ 2);
    expect(opacity(tester), inExclusiveRange(0, 1), reason: 'a fade, no cut');
    await tester.pumpAndSettle();
    expect(opacity(tester), 0);
  });

  testWidgets('the motion fills exactly the rect of the still', (tester) async {
    await live.load(url);
    await pumpPhoto(tester);
    await live.play();
    await tester.pumpAndSettle();

    final still = tester.getRect(find.byType(Image));
    expect(still.isEmpty, isFalse);
    expect(tester.getRect(find.byType(LiveMotionLayer)), still);
    // The 4:3 video covers the square still rather than sitting inside it with bars.
    final video = tester.getRect(find.byType(VideoPlayer));
    expect(video.height, moreOrLessEquals(still.height));
    expect(video.width, greaterThan(still.width));
    expect(video.center.dx, moreOrLessEquals(still.center.dx));
    live.stop();
  });

  testWidgets('a photo that was stepped to plays its muted hint once', (
    tester,
  ) async {
    await pumpPhoto(tester);
    await live.load(url, hint: true);
    await tester.pump();

    expect(platform.playCalls, 1);
    expect(platform.volumes.last, 0);
    expect(platform.seeks.last, const Duration(milliseconds: 2250));

    platform.complete();
    await tester.pumpAndSettle();
    expect(live.playing, isFalse);
    expect(platform.playCalls, 1);
  });

  testWidgets('no hint plays with animations disabled', (tester) async {
    await pumpPhoto(tester, disableAnimations: true);
    await live.load(url, hint: true);
    await tester.pump();

    expect(platform.playCalls, 0);
    expect(live.hintPending, isFalse);
  });

  testWidgets('no hint plays under Reduce Motion', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpPhoto(tester);
    await live.load(url, hint: true);
    await tester.pump();

    expect(platform.playCalls, 0);

    // A press and hold is the user's own request, so it still plays.
    await live.play();
    expect(platform.playCalls, 1);
    live.stop();
  });

  testWidgets('an unplayable motion draws nothing over the still', (
    tester,
  ) async {
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(failInit: true);
    await live.load(url, hint: true);
    await pumpPhoto(tester);

    expect(find.byType(VideoPlayer), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });
}
