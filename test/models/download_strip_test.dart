import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/download_strip.dart';

/// The choice of what a download removes, and which files it reaches
/// (#4496).
void main() {
  test('defaults to removing the location and keeping the camera', () {
    expect(DownloadStrip.defaults.query, {
      'stripLocation': 'true',
      'stripCamera': 'false',
    });
  });

  test('withLocation flips only the location', () {
    const strip = DownloadStrip(location: true, camera: true);
    expect(
      strip.withLocation(false),
      const DownloadStrip(location: false, camera: true),
    );
  });

  test('only JPEG, PNG and WebP can lose their location', () {
    for (final name in ['a.jpg', 'b.JPEG', 'c.png', 'd.webp']) {
      expect(canRemoveLocation(name), isTrue, reason: name);
    }
    for (final name in ['a.heic', 'b.tiff', 'c.CR2', 'd.mp4', 'e.txt']) {
      expect(canRemoveLocation(name), isFalse, reason: name);
    }
  });

  test('keepsLocationOf names the photos and videos it cannot reach', () {
    const on = DownloadStrip.defaults;
    expect(on.keepsLocationOf('IMG_1.HEIC'), isTrue);
    expect(on.keepsLocationOf('clip.mov'), isTrue);
    expect(on.keepsLocationOf('raw.dng'), isTrue);
    expect(on.keepsLocationOf('a.jpg'), isFalse);
    expect(on.keepsLocationOf('notes.txt'), isFalse);
    expect(on.keepsLocationOf('Trip.zip'), isFalse);
    expect(on.withLocation(false).keepsLocationOf('IMG_1.HEIC'), isFalse);
  });
}
