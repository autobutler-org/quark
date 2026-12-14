import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/key_photo_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/services/video_frames.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';

/// #4159: choosing a Live Photo's key photo by scrubbing its motion.
void main() {
  final url = Uri.parse('https://quark.test/media/IMG_0001.MOV');

  _GatedSeekPlatform install({bool failInit = false}) {
    final platform = _GatedSeekPlatform(
      failInit: failInit,
      duration: const Duration(seconds: 3),
    );
    VideoPlayerPlatform.instance = platform;
    return platform;
  }

  KeyPhotoController controllerFor({
    PhotoKeyFrame? current,
    _FakeFrames? frames,
    List<({Duration offset, Uint8List frame})>? saved,
    List<String>? resets,
    Object? saveError,
  }) {
    final controller = KeyPhotoController(
      relPath: 'IMG_0001.HEIC',
      serial: null,
      motionUrl: url,
      current: current,
      openFrames: (_) async => frames ?? _FakeFrames(),
      saveFrame: (relPath, {serial, required offset, required frame}) async {
        if (saveError != null) throw saveError;
        saved?.add((offset: offset, frame: frame));
        return PhotoKeyFrame(offset: offset, version: 'v2', mine: true);
      },
      resetFrame: (relPath, {serial}) async => resets?.add(relPath),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  testWidgets('loads paused at the start, 30 frames a second', (tester) async {
    install();
    final controller = controllerFor();
    expect(controller.status, KeyPhotoStatus.loading);
    await controller.load();

    expect(controller.status, KeyPhotoStatus.ready);
    expect(controller.duration, const Duration(seconds: 3));
    expect(controller.frameCount, 90);
    expect(controller.position, Duration.zero);
    expect(controller.canSave, isTrue, reason: 'no key photo yet');
    expect(controller.hasChanges, isFalse, reason: 'nothing moved');
  });

  testWidgets('opens on the current key photo, which cannot be saved again', (
    tester,
  ) async {
    final platform = install();
    final controller = controllerFor(
      current: const PhotoKeyFrame(
        offset: Duration(milliseconds: 1500),
        version: 'v1',
      ),
    );
    await controller.load();

    expect(controller.position, const Duration(milliseconds: 1500));
    expect(platform.seeks.last, const Duration(milliseconds: 1500));
    expect(controller.canSave, isFalse);

    controller.step(1);
    expect(controller.canSave, isTrue);
    expect(controller.hasChanges, isTrue);
    controller.step(-1);
    expect(controller.canSave, isFalse, reason: 'back on the key photo');
  });

  testWidgets('an unplayable motion leaves nothing to scrub', (tester) async {
    install(failInit: true);
    final controller = controllerFor();
    await controller.load();

    expect(controller.status, KeyPhotoStatus.unplayable);
    expect(controller.canSave, isFalse);
    controller.scrubTo(const Duration(seconds: 1));
    expect(controller.position, Duration.zero);
  });

  testWidgets('scrubbing snaps to frames and steps clamp at the ends', (
    tester,
  ) async {
    install();
    final controller = controllerFor();
    await controller.load();

    controller.scrubTo(const Duration(milliseconds: 1010));
    expect(controller.position, const Duration(milliseconds: 1000));
    controller.step(-100);
    expect(controller.position, Duration.zero);
    controller.step(1000);
    expect(
      controller.position,
      const Duration(seconds: 3) * (89 / 90),
      reason: 'the last frame',
    );
  });

  testWidgets('one seek in flight; only the latest position follows it', (
    tester,
  ) async {
    final platform = install();
    final controller = controllerFor();
    await controller.load();
    await tester.pump();
    final before = platform.seeks.length;
    platform.seekGate = Completer<void>();

    controller.scrubTo(const Duration(milliseconds: 500));
    controller.scrubTo(const Duration(milliseconds: 1000));
    controller.scrubTo(const Duration(milliseconds: 1500));
    await tester.pump();
    expect(platform.seeks.length, before + 1, reason: 'the rest wait');

    platform.seekGate!.complete();
    platform.seekGate = null;
    await tester.pump();
    await tester.pump();
    expect(platform.seeks.sublist(before), [
      const Duration(milliseconds: 500),
      const Duration(milliseconds: 1500),
    ]);
  });

  testWidgets('tiles render once per count, each from the middle of its '
      'stretch', (tester) async {
    install();
    final frames = _FakeFrames();
    final controller = controllerFor(frames: frames);
    await controller.load();

    expect(controller.tile(0, 3), isNull, reason: 'still rendering');
    await tester.pump();
    await tester.pump();
    expect(controller.tile(0, 3), isNotNull);
    expect(controller.tile(2, 3), isNotNull);
    expect(frames.reads, [
      (const Duration(milliseconds: 500), 200),
      (const Duration(milliseconds: 1500), 200),
      (const Duration(milliseconds: 2500), 200),
    ]);
  });

  testWidgets('save renders the frame under the handle at full size', (
    tester,
  ) async {
    install();
    final frames = _FakeFrames();
    final saved = <({Duration offset, Uint8List frame})>[];
    final controller = controllerFor(frames: frames, saved: saved);
    await controller.load();
    controller.scrubTo(const Duration(seconds: 2));

    final result = await controller.save();

    expect(result?.offset, const Duration(seconds: 2));
    expect(frames.reads.last, (const Duration(seconds: 2), 2048));
    expect(saved.single.offset, const Duration(seconds: 2));
    expect(controller.status, KeyPhotoStatus.ready);
    expect(controller.hasChanges, isFalse);
  });

  testWidgets('a failed save keeps the handle and says why', (tester) async {
    install();
    final controller = controllerFor(saveError: Exception('offline'));
    await controller.load();
    controller.scrubTo(const Duration(seconds: 2));

    expect(await controller.save(), isNull);
    expect(controller.error, isA<Exception>());
    expect(controller.status, KeyPhotoStatus.ready);
    expect(controller.position, const Duration(seconds: 2));
    expect(controller.hasChanges, isTrue);
  });

  testWidgets('reset puts the camera still back', (tester) async {
    install();
    final resets = <String>[];
    final controller = controllerFor(
      current: const PhotoKeyFrame(offset: Duration(seconds: 1), version: 'v'),
      resets: resets,
    );
    await controller.load();

    expect(await controller.resetToOriginal(), isTrue);
    expect(resets, ['IMG_0001.HEIC']);
  });

  test('renderAndSaveKeyFrame renders, saves and closes', () async {
    final frames = _FakeFrames();
    final saved = <Duration>[];
    final result = await renderAndSaveKeyFrame(
      relPath: 'IMG_0001.HEIC',
      serial: null,
      motionUrl: url,
      offset: const Duration(seconds: 1),
      openFrames: (_) async => frames,
      saveFrame: (relPath, {serial, required offset, required frame}) async {
        saved.add(offset);
        return PhotoKeyFrame(offset: offset, version: 'v');
      },
    );

    // Frame reading is off in the test host, which is neither a phone, a
    // Linux desktop nor a browser; elsewhere it renders and saves.
    if (canReadVideoFrames) {
      expect(result?.offset, const Duration(seconds: 1));
      expect(saved, [const Duration(seconds: 1)]);
      expect(frames.closed, isTrue);
    } else {
      expect(result, isNull);
    }
  });
}

class _FakeFrames implements VideoFrames {
  final List<(Duration, int)> reads = [];
  bool closed = false;

  @override
  Future<Uint8List?> frameAt(Duration at, {required int longEdge}) async {
    reads.add((at, longEdge));
    return Uint8List.fromList([0xFF, 0xD8, 0xFF]);
  }

  @override
  Future<void> close() async => closed = true;
}

class _GatedSeekPlatform extends FakeVideoPlayerPlatform {
  _GatedSeekPlatform({super.failInit, super.duration});

  Completer<void>? seekGate;

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    await super.seekTo(playerId, position);
    final gate = seekGate;
    if (gate != null) await gate.future;
  }
}
