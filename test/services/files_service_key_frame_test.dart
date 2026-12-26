import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// #4159: a Live Photo's key photo is saved as the frame's time and the
/// frame this device rendered, and reset to the camera's still.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  final frame = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);

  test('Make key photo sends the time and the frame', () async {
    answer(200, {
      'offsetMs': 1533,
      'shared': true,
      'mine': true,
      'version': 'ab12',
      'needsImage': false,
    });

    final saved = await FilesService.savePhotoKeyFrame(
      'Trip/IMG_1.HEIC',
      serial: 'USB1',
      offset: const Duration(milliseconds: 1533),
      frame: frame,
    );

    expect(saved.offset, const Duration(milliseconds: 1533));
    expect(saved.shared, isTrue);
    expect(saved.version, 'ab12');
    final request = requests.single;
    expect(request.method, 'PUT');
    expect(request.url.path, '$apiBasePath/photos/key-frame');
    expect(request.url.queryParameters, {
      'relPath': 'Trip/IMG_1.HEIC',
      'serial': 'USB1',
      'offsetMs': '1533',
    });
    expect(request.headers['content-type'], startsWith('multipart/form-data'));
    expect(latin1.decode(request.bodyBytes), contains('name="frame"'));
  });

  test('a refused key photo is an ApiException carrying the status', () async {
    answer(400, {'error': 'not a frame'});

    await expectLater(
      FilesService.savePhotoKeyFrame(
        'Trip/IMG_1.HEIC',
        offset: Duration.zero,
        frame: frame,
      ),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 400)),
    );
  });

  test('Reset to original deletes the choice', () async {
    answer(204, null);

    await FilesService.resetPhotoKeyFrame('Trip/IMG_1.HEIC');

    final request = requests.single;
    expect(request.method, 'DELETE');
    expect(request.url.path, '$apiBasePath/photos/key-frame');
    expect(request.url.queryParameters, {'relPath': 'Trip/IMG_1.HEIC'});
  });
}
