import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:quark/utils/picture_size.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reads the size a picture is displayed at', () async {
    final picture = img.Image(width: 60, height: 20);
    expect(await pictureSize(img.encodePng(picture)), (width: 60, height: 20));

    // A phone stores a portrait photo on its side and says so in its EXIF.
    picture.exif.imageIfd.orientation = 6;
    expect(await pictureSize(img.encodeJpg(picture)), (width: 20, height: 60));
  });

  test('bytes that are no picture have no size', () async {
    expect(await pictureSize(Uint8List.fromList(const [1, 2, 3])), isNull);
    expect(await pictureSize(Uint8List(0)), isNull);
  });
}
