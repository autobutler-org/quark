import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/thumbnail_version.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/photos_scale_scroll_harness.dart';

/// How many photos the synthetic library holds. CI runs 2,000; the full
/// 10,000 the ticket names runs with
/// `flutter test --dart-define=PHOTOS_SCALE_COUNT=10000 <this file>`.
const _count = int.fromEnvironment('PHOTOS_SCALE_COUNT', defaultValue: 2000);

/// #3484: a library thousands of photos deep, flung to the bottom and back
/// three times while the image cache is held too small to keep what leaves
/// the screen, shows every tile its own picture: never black (#3366), never a
/// neighbor's, never a placeholder for longer than 2 s. Scrolling back asks
/// neither for listing pages nor for thumbnails in a loop, and the pinned
/// section header is the one over the photos under it.
///
/// The fixture generator, fling sequence, and assertions live in
/// `test/support/photos_scale_scroll_harness.dart`, shared with
/// `integration_test/photos_scale_scroll_test.dart` (#4670).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final harness = PhotosScaleScrollHarness(count: _count);

  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(PhotosScaleScrollHarness.installChannelMocks);
  tearDownAll(PhotosScaleScrollHarness.uninstallChannelMocks);

  testWidgets('encodeSolidPng produces decodable PNGs for every tile size', (
    tester,
  ) async {
    for (final (i, side) in const [8, 24, 64, 512].indexed) {
      final color = PhotosScaleScrollHarness.colorOf(i);
      final bytes = PhotosScaleScrollHarness.encodeSolidPng(color, side);
      final decoded = await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        final rgba = await frame.image.toByteData();
        final result = (
          width: frame.image.width,
          height: frame.image.height,
          pixel: Color.fromARGB(
            rgba!.getUint8(3),
            rgba.getUint8(0),
            rgba.getUint8(1),
            rgba.getUint8(2),
          ),
        );
        frame.image.dispose();
        codec.dispose();
        return result;
      });
      expect(decoded!.width, side);
      expect(decoded.height, side);
      expect(decoded.pixel, color);
    }
  });

  // The Chrome run failed every night because the version PhotosController puts
  // on a thumbnail URL landed inside the picture's own data (#5211).
  testWidgets('a data URI still decodes once a version is added to it', (
    tester,
  ) async {
    for (final i in const [0, 1, 2, 3]) {
      final url = withThumbnailVersion(
        harness.dataUriFor('p$i.png'),
        '1700000000.0',
      );
      final samples = await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(
          url.data!.contentAsBytes(),
        );
        final image = (await codec.getNextFrame()).image;
        final colors = await PhotosScaleScrollHarness.samplesOf(image);
        image.dispose();
        codec.dispose();
        return colors;
      });
      expect(samples, everyElement(harness.library[i].color));
    }
  });

  // The iOS Simulator resizes with a filter that blends the outermost pixels
  // into transparency; a corner that is really black still has to fail (#5211).
  testWidgets('samples skip the edge pixels but not a black corner', (
    tester,
  ) async {
    const own = Color(0xFF404040);
    Future<List<Color>> samples({required bool blackCorner}) async =>
        (await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder)
            ..drawRect(
              const Rect.fromLTWH(1, 1, 398, 398),
              Paint()..color = own,
            );
          if (blackCorner) {
            canvas.drawRect(
              const Rect.fromLTWH(0, 0, 100, 100),
              Paint()..color = const Color(0xFF000000),
            );
          }
          final picture = recorder.endRecording();
          final image = await picture.toImage(400, 400);
          final colors = await PhotosScaleScrollHarness.samplesOf(image);
          image.dispose();
          picture.dispose();
          return colors!;
        }))!;

    expect(await samples(blackCorner: false), everyElement(own));
    expect(await samples(blackCorner: true), contains(const Color(0xFF000000)));
  });

  for (final (label, size) in [
    ('phone', const Size(390, 844)),
    ('desktop', const Size(1440, 900)),
  ]) {
    testWidgets('$label: $_count photos flung to the bottom and back '
        '${PhotosScaleScrollHarness.defaultRounds} times show every tile its '
        'own picture', (tester) async {
      await harness.run(tester, label: label, viewportSize: size);
    });
  }
}
