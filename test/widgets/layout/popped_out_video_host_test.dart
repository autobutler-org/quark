import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/popped_out_video_host.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../../support/fake_video_player_platform.dart';
import '../../support/pump.dart';

/// #5841: the button on a video's page, with the phone's side of the channel
/// faked.
void main() {
  const channel = MethodChannel('org.autobutler.quark/picture_in_picture');
  const messenger = 'org.autobutler.quark/picture_in_picture';
  const pip = Size(240, 135);
  final button = find.byKey(const ValueKey('video_picture_in_picture_button'));
  final alone = find.byKey(const ValueKey('popped_out_video'));

  late VideoPlayerPlatform original;
  late FakeVideoPlayerPlatform platform;
  late List<MethodCall> calls;
  late List<Duration> saved;
  late bool supported;
  late bool starts;

  setUp(() {
    original = VideoPlayerPlatform.instance;
    platform = VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
      duration: const Duration(minutes: 1),
    );
    calls = [];
    saved = [];
    supported = true;
    starts = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'isSupported' => supported,
            'start' => starts,
            _ => null,
          };
        });
  });
  tearDown(() {
    VideoPlayerPlatform.instance = original;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> run(WidgetTester tester) async {
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> changed(
    WidgetTester tester, {
    required bool isOpen,
    bool closed = false,
  }) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      messenger,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('changed', {'isOpen': isOpen, 'closed': closed}),
      ),
      (_) {},
    );
    await run(tester);
  }

  Future<void> openPage(WidgetTester tester, {Size? size}) async {
    setViewport(tester, size ?? narrowViewport);
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => PoppedOutVideoHost(
          video: VideoWindowController.instance,
          child: child!,
        ),
        home: VideoViewerPage(
          url: Uri.http('quark.test', '$apiBasePath/files/download', {
            'filePath': 'a.mp4',
          }),
          name: 'a.mp4',
          canAutoplay: () => true,
          loadPlayback: (_, {serial}) async => const PlaybackPosition(),
          savePlayback:
              (_, {serial, required position, required duration}) async {
                saved.add(position);
                return PlaybackPosition(position: position);
              },
        ),
      ),
    );
    await run(tester);
  }

  Future<void> tapButton(WidgetTester tester) async {
    await tester.ensureVisible(button);
    await tester.tap(button);
    await run(tester);
  }

  /// The page's player is disposed outside the fake clock.
  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  VideoPlayerController player(WidgetTester tester) =>
      tester.widget<VideoPlayer>(find.byType(VideoPlayer).last).controller;

  Iterable<String> methods() => calls.map((call) => call.method);

  testBothViewports('Android draws only the video in its window, and the page '
      'is as it was after', (tester, size) async {
    await openPage(tester, size: size);
    final page = tester.state(find.byType(VideoViewerPage));
    final laidOut = tester.getSize(find.byType(VideoViewerPage));
    await tapButton(tester);
    final start = calls.lastWhere((call) => call.method == 'start');
    expect((start.arguments as Map)['aspectRatio'], closeTo(16 / 9, 0.01));

    await changed(tester, isOpen: true);
    setViewport(tester, pip);
    await run(tester);
    expect(alone, findsOneWidget);
    expect(tester.getSize(alone), pip);
    // Everything else is there, but neither drawn nor touched.
    expect(find.byType(VideoViewerPage), findsNothing);
    expect(button, findsNothing);
    expect(
      find.descendant(of: alone, matching: find.byType(VideoPlayer)),
      findsOneWidget,
    );
    expect(
      tester.getSize(find.byType(VideoViewerPage, skipOffstage: false)),
      laidOut,
    );
    platform.position = const Duration(seconds: 30);
    await run(tester);

    setViewport(tester, size);
    await changed(tester, isOpen: false);
    expect(alone, findsNothing);
    expect(tester.state(find.byType(VideoViewerPage)), same(page));
    expect(player(tester).value.isPlaying, isTrue);
    expect(player(tester).value.position, const Duration(seconds: 30));
    expect(platform.created, 1);
    expect(tester.takeException(), isNull);
    await closePage(tester);
  });

  testWidgets('closing the window saves the place', (tester) async {
    await openPage(tester);
    await tapButton(tester);
    await changed(tester, isOpen: true);
    platform.position = const Duration(seconds: 42);
    await changed(tester, isOpen: false, closed: true);
    expect(saved.last, const Duration(seconds: 42));
    expect(player(tester).value.isPlaying, isFalse);
    await closePage(tester);
  });

  testWidgets('on iOS the page stays, and the button brings the video back', (
    tester,
  ) async {
    await openPage(tester);
    await tapButton(tester);
    final start = calls.lastWhere((call) => call.method == 'start');
    expect((start.arguments as Map)['url'], player(tester).dataSource);
    expect((start.arguments as Map)['area'], hasLength(4));

    await changed(tester, isOpen: true);
    expect(alone, findsNothing);
    expect(find.byTooltip('Exit picture-in-picture'), findsOneWidget);
    await tapButton(tester);
    expect(methods(), contains('stop'));
    await changed(tester, isOpen: false);
    expect(find.byTooltip('Picture-in-picture'), findsOneWidget);
    expect(player(tester).value.isPlaying, isTrue);
    await closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('says so when the phone refuses', (tester) async {
    starts = false;
    await openPage(tester);
    await tapButton(tester);
    expect(find.text(Errors.pictureInPictureRefused), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('there is no button on a phone without it', (tester) async {
    supported = false;
    await openPage(tester);
    expect(button, findsNothing);
    await closePage(tester);
  });

  testWidgets(
    'there is no button in the desktop apps',
    (tester) async {
      await openPage(tester);
      expect(button, findsNothing);
      expect(calls, isEmpty);
      await closePage(tester);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );
}
