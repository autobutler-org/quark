import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/key_photo_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/pages/key_photo_page.dart';
import 'package:quark/services/video_frames.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';

/// A 1 × 1 PNG standing in for the photo and its frames.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

/// #4159: the key photo picker over the photo viewer.
void main() {
  final url = Uri.parse('https://quark.test/media/IMG_0001.MOV');
  late List<Duration> saves;
  late int resets;
  late bool failSave;

  setUp(() {
    saves = [];
    resets = 0;
    failSave = false;
    VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
      duration: const Duration(seconds: 3),
    );
  });

  KeyPhotoController controller({
    PhotoKeyFrame? current,
    bool failInit = false,
  }) {
    if (failInit) {
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(failInit: true);
    }
    return KeyPhotoController(
      relPath: 'IMG_0001.HEIC',
      serial: null,
      motionUrl: url,
      current: current,
      openFrames: (_) async => _PngFrames(),
      saveFrame: (relPath, {serial, required offset, required frame}) async {
        if (failSave) throw Exception('offline');
        saves.add(offset);
        return PhotoKeyFrame(offset: offset, version: 'v2', mine: true);
      },
      resetFrame: (relPath, {serial}) async => resets++,
    );
  }

  /// Pushes the page over a home screen and returns what it popped with.
  Future<List<KeyPhotoOutcome?>> open(
    WidgetTester tester,
    KeyPhotoController controller, {
    PhotoKeyFrame? current,
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final popped = <KeyPhotoOutcome?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => popped.add(
                await Navigator.of(context).push<KeyPhotoOutcome>(
                  MaterialPageRoute(
                    builder: (_) => KeyPhotoPage(
                      relPath: 'IMG_0001.HEIC',
                      motionUrl: url,
                      still: MemoryImage(Uint8List.fromList(_png)),
                      current: current,
                      controller: controller,
                    ),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return popped;
  }

  FilledButton make(WidgetTester tester) => tester.widget<FilledButton>(
    find.byKey(const ValueKey('live_key_photo_make')),
  );

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('lays out at ${size.width.toInt()} wide', (tester) async {
      const current = PhotoKeyFrame(offset: Duration(seconds: 1), version: 'v');
      await open(
        tester,
        controller(current: current),
        current: current,
        size: size,
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Key photo'), findsOneWidget);
      expect(find.byType(LiveFrameStrip), findsOneWidget);
      expect(find.byKey(const ValueKey('live_key_photo_cancel')), findsOne);
      expect(find.byKey(const ValueKey('live_key_photo_reset')), findsOne);
    });
  }

  testWidgets('Make key photo saves the frame under the handle and pops', (
    tester,
  ) async {
    final c = controller();
    final popped = await open(tester, c);
    expect(
      find.byKey(const ValueKey('live_key_photo_reset')),
      findsNothing,
      reason: 'the camera still is already shown',
    );
    c.scrubTo(const Duration(seconds: 2));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('live_key_photo_make')));
    await tester.pumpAndSettle();

    expect(saves, [const Duration(seconds: 2)]);
    expect(popped.single?.keyFrame?.offset, const Duration(seconds: 2));
  });

  testWidgets('Make key photo is disabled on the current key photo', (
    tester,
  ) async {
    const current = PhotoKeyFrame(offset: Duration(seconds: 1), version: 'v');
    final c = controller(current: current);
    await open(tester, c, current: current);

    expect(make(tester).onPressed, isNull);
    expect(find.byKey(const ValueKey('live_key_photo_reset')), findsOne);
  });

  testWidgets('Reset to original resets and pops with no key photo', (
    tester,
  ) async {
    const current = PhotoKeyFrame(offset: Duration(seconds: 1), version: 'v');
    final popped = await open(
      tester,
      controller(current: current),
      current: current,
    );

    await tester.tap(find.byKey(const ValueKey('live_key_photo_reset')));
    await tester.pumpAndSettle();

    expect(resets, 1);
    expect(popped.single, isNotNull);
    expect(popped.single!.keyFrame, isNull);
  });

  testWidgets('a failed save stays open and says so', (tester) async {
    failSave = true;
    final popped = await open(tester, controller());

    await tester.tap(find.byKey(const ValueKey('live_key_photo_make')));
    await tester.pumpAndSettle();

    expect(popped, isEmpty);
    expect(find.text("Couldn't save the key photo."), findsOneWidget);
  });

  testWidgets('Cancel after moving asks, and Keep editing stays', (
    tester,
  ) async {
    final c = controller();
    final popped = await open(tester, c);
    c.step(5);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('live_key_photo_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('Discard your change?'), findsOneWidget);
    expect(find.text('Keep editing'), findsOneWidget);

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.byType(KeyPhotoPage), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('live_key_photo_cancel')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(KeyPhotoPage), findsNothing);
    expect(popped, [null]);
    expect(saves, isEmpty);
  });

  testWidgets('Cancel without moving leaves at once', (tester) async {
    final popped = await open(tester, controller());

    await tester.tap(find.byKey(const ValueKey('live_key_photo_cancel')));
    await tester.pumpAndSettle();

    expect(find.byType(KeyPhotoPage), findsNothing);
    expect(popped, [null]);
  });

  testWidgets('a motion that will not play says so and cannot be saved', (
    tester,
  ) async {
    await open(tester, controller(failInit: true));

    expect(find.byKey(const ValueKey('live_key_photo_unplayable')), findsOne);
    expect(make(tester).onPressed, isNull);
  });
}

class _PngFrames implements VideoFrames {
  @override
  Future<Uint8List?> frameAt(Duration at, {required int longEdge}) async =>
      Uint8List.fromList(_png);

  @override
  Future<void> close() async {}
}
