import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/media_kit.dart';
import 'package:quark/services/client_thumbnails_io.dart';
import 'package:quark/services/local_media_proxy.dart';
import 'package:quark/services/media_kit_music_engine.dart';
import 'package:quark/services/video_frames_io.dart';
import 'package:quark_widgets/quark_widgets.dart' show EqualizerSettings;

/// Plays, seeks and reads frames with the libmpv a desktop build ships
/// (#5678), which the fakes in the other suites cannot vouch for. It runs
/// where `QUARK_TEST_LIBMPV` names that library, which
/// `make test/integration/frontend/desktop-media` sets after a build.
void main() {
  final library = Platform.environment['QUARK_TEST_LIBMPV'] ?? '';
  const videos = 'internal/videos/testdata';

  /// Serves the repository's own files with byte ranges, as the Quark does.
  Future<HttpServer> serve() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final file = File(request.uri.path.substring(1));
      final length = await file.length();
      final range = RegExp(
        r'bytes=(\d+)-(\d*)',
      ).firstMatch(request.headers.value('range') ?? '');
      final start = int.parse(range?[1] ?? '0');
      final last = int.tryParse(range?[2] ?? '') ?? length - 1;
      final response = request.response
        ..statusCode = range == null ? 200 : 206
        ..contentLength = last - start + 1
        ..headers.set('accept-ranges', 'bytes');
      if (range != null) {
        response.headers.set('content-range', 'bytes $start-$last/$length');
      }
      try {
        await response.addStream(file.openRead(start, last + 1));
        await response.close();
      } on Object {
        // The player hung up to seek.
      }
    });
    return server;
  }

  group('the bundled libmpv', () {
    late HttpServer server;
    late LocalMediaProxy proxy;

    Future<Uri> proxied(String path) async {
      proxy = await LocalMediaProxy.start(
        Uri.parse('http://127.0.0.1:${server.port}/$path'),
        headers: const {},
      );
      addTearDown(proxy.close);
      return proxy.localUrl;
    }

    /// A player that keeps time without a sound card, which CI has none of.
    Future<Player> silentPlayer() async {
      final player = Player();
      await (player.platform! as NativePlayer).setProperty('ao', 'null');
      return player;
    }

    setUpAll(() => MediaKit.ensureInitialized(libmpv: library));
    setUp(() async => server = await serve());
    tearDown(() => server.close(force: true));

    for (final (name, width, height) in [
      ('h264-aac.mp4', 128, 72),
      ('h264-aac.mkv', 128, 72),
      ('vp9-opus.webm', 128, 72),
      ('no-audio.mp4', 128, 72),
      ('rotate-90.mp4', 72, 128),
    ]) {
      test('makes the upload thumbnail of $name', () async {
        final thumbnail = await renderThumbnailFromPathPlatform(
          name,
          File('$videos/$name').absolute.path,
        );
        final image = img.decodeJpg(thumbnail!)!;
        expect((image.width, image.height), (width, height));
      });
    }

    test('makes no thumbnail of a video with no picture', () async {
      final file = File('$videos/audio-only.mp4').absolute;
      expect(
        await renderThumbnailFromPathPlatform('audio-only.mp4', file.path),
        isNull,
      );
    });

    test('makes a thumbnail and reads frames through the proxy', () async {
      final url = await proxied('$videos/h264-gop12.mp4');
      expect(
        await renderVideoThumbnailFromUrlPlatform('h264-gop12.mp4', url),
        isNotNull,
      );
      final frames = await openVideoFramesPlatform(url);
      addTearDown(frames.close);
      final jpegs = [
        for (final ms in [0, 1000, 3000])
          await frames.frameAt(Duration(milliseconds: ms), longEdge: 64),
      ];
      expect(img.decodeJpg(jpegs.first!)!.width, 64);
      expect(jpegs[1], isNot(jpegs[0]));
      expect(jpegs[2], isNotNull);
    });

    test('plays and seeks a video through the proxy', () async {
      final url = await proxied('$videos/h264-gop12.mp4');
      final player = await silentPlayer();
      addTearDown(player.dispose);
      await (player.platform! as NativePlayer).setProperty('vid', 'auto');
      // The size is an event of its own, which can come after the position's.
      final width = player.stream.width.firstWhere((w) => (w ?? 0) > 0);
      await player.open(Media('$url'), play: false);
      await player.stream.duration.firstWhere((d) => d > Duration.zero);
      const target = Duration(seconds: 2);
      await player.seek(target);
      await player.play();
      await player.stream.position.firstWhere((p) => p > target);
      expect(await width, greaterThan(0));
      expect(proxy.lastUpstreamError, isNull);
    });

    test('plays music through the equalizer, seeks, and plays on', () async {
      final player = await silentPlayer();
      final errors = <String>[];
      final listening = player.stream.error.listen(errors.add);
      addTearDown(listening.cancel);
      final engine = MediaKitMusicEngine(player: () => player);
      addTearDown(engine.dispose);
      await engine.setEqualizer(
        EqualizerSettings(enabled: true, gainsDb: List.filled(10, 3)),
      );
      await engine.load(await proxied('assets/demo/music/first-light.mp3'));
      await engine.setNext(await proxied('assets/demo/music/slow-tide.mp3'));
      await engine.play();
      await engine.seekTo(const Duration(seconds: 23));
      await engine.advanced.first;
      expect(errors, isEmpty);
    });
  }, skip: library.isEmpty ? 'QUARK_TEST_LIBMPV is not set' : false);
}
