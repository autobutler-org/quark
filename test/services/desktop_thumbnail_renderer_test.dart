import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:quark/services/desktop_thumbnail_renderer.dart';
import 'package:quark/services/video_frames.dart';

class _FakeCodecs {
  final calls = <String>[];
  Duration? duration = const Duration(minutes: 1);
  bool fail = false;
  Completer<void>? hang;

  DesktopThumbnailCodecs build() => DesktopThumbnailCodecs(
    videoDuration: (source) async {
      calls.add('duration $source');
      return duration;
    },
    videoFrame: (source, {required longEdge, required at}) async {
      calls.add('frame $source $longEdge ${at.inMilliseconds}');
      await hang?.future;
      if (fail) throw Exception('no decoder');
      return Uint8List.fromList([1, 2, 3]);
    },
  );
}

void main() {
  test('a long video is framed two seconds in at the long edge', () async {
    final fake = _FakeCodecs();
    final thumbnail = await renderDesktopVideoThumbnail(
      name: 'a.mp4',
      source: '/v/a.mp4',
      codecs: fake.build(),
    );
    expect(thumbnail, [1, 2, 3]);
    expect(fake.calls, ['duration /v/a.mp4', 'frame /v/a.mp4 400 2000']);
  });

  test('a short video is framed a tenth of the way in', () async {
    final fake = _FakeCodecs()..duration = const Duration(seconds: 10);
    await renderDesktopVideoThumbnail(
      name: 'a.mov',
      source: '/v/a.mov',
      codecs: fake.build(),
    );
    expect(fake.calls.last, 'frame /v/a.mov 400 1000');
  });

  test('an unknown length falls back to two seconds', () async {
    final fake = _FakeCodecs()..duration = null;
    await renderDesktopVideoThumbnail(
      name: 'a.mp4',
      source: '/v/a.mp4',
      codecs: fake.build(),
    );
    expect(fake.calls.last, 'frame /v/a.mp4 400 2000');
  });

  test('a photo renders nothing', () async {
    final fake = _FakeCodecs();
    expect(
      await renderDesktopVideoThumbnail(
        name: 'a.jpg',
        source: '/v/a.jpg',
        codecs: fake.build(),
      ),
      isNull,
    );
    expect(fake.calls, isEmpty);
  });

  test('a decoder failure returns null instead of throwing', () async {
    final fake = _FakeCodecs()..fail = true;
    expect(
      await renderDesktopVideoThumbnail(
        name: 'a.mp4',
        source: '/v/a.mp4',
        codecs: fake.build(),
      ),
      isNull,
    );
  });

  test('a render that hangs is given up on after the timeout', () async {
    final fake = _FakeCodecs()..hang = Completer<void>();
    expect(
      await renderDesktopVideoThumbnail(
        name: 'a.mp4',
        source: '/v/a.mp4',
        codecs: fake.build(),
        timeout: const Duration(milliseconds: 10),
      ),
      isNull,
    );
  });

  group('encodeVideoFrame', () {
    /// A frame whose left half is red and right half blue, in rows padded
    /// by [padding] bytes.
    img.Image encode({
      required int width,
      required int height,
      int rotate = 0,
      int padding = 0,
      int longEdge = 40,
    }) {
      final stride = width * 4 + padding;
      final bgra = Uint8List(stride * height);
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          bgra[y * stride + x * 4 + (x < width / 2 ? 2 : 0)] = 255;
        }
      }
      return img.decodeJpg(
        encodeVideoFrame((
          bgra: bgra,
          width: width,
          height: height,
          rotate: rotate,
          longEdge: longEdge,
        )),
      )!;
    }

    void expectRed(img.Pixel pixel) => expect(pixel.r, greaterThan(pixel.b));
    void expectBlue(img.Pixel pixel) => expect(pixel.b, greaterThan(pixel.r));

    test('fits the frame in the square with its colors in place', () {
      final image = encode(width: 160, height: 80, padding: 32);
      expect((image.width, image.height), (40, 20));
      expectRed(image.getPixel(4, 10));
      expectBlue(image.getPixel(35, 10));
    });

    test('does not enlarge a small frame', () {
      final image = encode(width: 32, height: 16);
      expect((image.width, image.height), (32, 16));
    });

    test('turns a frame clockwise', () {
      final image = encode(width: 160, height: 80, rotate: 90);
      expect((image.width, image.height), (20, 40));
      expectRed(image.getPixel(10, 4));
      expectBlue(image.getPixel(10, 35));
    });
  });

  test('every desktop reads video frames', () {
    final isDesktop =
        Platform.isLinux || Platform.isMacOS || Platform.isWindows;
    expect(hasDesktopVideoRenderer, isDesktop);
    expect(canReadVideoFrames, isDesktop);
  });
}
