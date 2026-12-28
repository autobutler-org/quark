import 'dart:typed_data';
import 'dart:ui' as ui;

/// The size in pixels of the picture [encoded] as it is displayed, after any
/// rotation in its metadata, or null when this device cannot decode it
/// (#5836). A native build reads it without decoding the picture.
Future<({int width, int height})?> pictureSize(Uint8List encoded) async {
  ({int width, int height})? size;
  try {
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(encoded),
      getTargetSize: (width, height) {
        size = (width: width, height: height);
        return const ui.TargetImageSize(width: 1, height: 1);
      },
    );
    codec.dispose();
  } on Object {
    return null;
  }
  return size;
}
