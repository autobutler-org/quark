import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// #4163: an edit is finished with Save, over the photo, or Save as copy.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  final edit = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);

  test('Save sends the edit to replace the photo', () async {
    answer(200, {'relPath': 'Trip/beach.jpg'});

    final saved = await FilesService.savePhotoEdit(
      'Trip/beach.jpg',
      edit,
      serial: 'USB1',
    );

    expect(saved, 'Trip/beach.jpg');
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '$apiBasePath/photos/edit');
    expect(request.url.queryParameters, {
      'relPath': 'Trip/beach.jpg',
      'serial': 'USB1',
      'mode': 'replace',
    });
    expect(request.bodyBytes, edit);
  });

  test('Save as copy names the folder picked and returns the copy', () async {
    answer(200, {'relPath': 'Edits/beach (edited).jpg'});

    final saved = await FilesService.savePhotoEdit(
      'Trip/beach.jpg',
      edit,
      asCopy: true,
      destDir: 'Edits',
    );

    expect(saved, 'Edits/beach (edited).jpg');
    expect(requests.single.url.queryParameters, {
      'relPath': 'Trip/beach.jpg',
      'serial': '',
      'mode': 'copy',
      'destDir': 'Edits',
    });
  });

  test('a refused save is an ApiException carrying the status', () async {
    answer(422, {'error': 'not in the photo\'s own format'});

    await expectLater(
      FilesService.savePhotoEdit('Trip/phone.heic', edit),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 422)),
    );
  });

  test('Revert names the photo', () async {
    answer(200, <String, Object>{});

    await FilesService.revertPhotoEdit('Trip/beach.jpg', serial: 'USB1');

    final request = requests.single;
    expect(request.url.path, '$apiBasePath/photos/edit/revert');
    expect(jsonDecode(request.body), {
      'relPath': 'Trip/beach.jpg',
      'serial': 'USB1',
    });
  });

  test('metadata says whether an edit was saved over the photo', () {
    Map<String, dynamic> json([String? originalPath]) => {
      'fileName': 'beach.jpg',
      'fileSize': 10,
      'mtime': 1,
      'width': 4,
      'height': 3,
      'albums': <Object>[],
      'originalPath': ?originalPath,
    };

    expect(PhotoMetadata.fromJson(json()).isEdited, isFalse);
    final edited = PhotoMetadata.fromJson(
      json('Trip/.quark-originals/beach.jpg'),
    );
    expect(edited.isEdited, isTrue);
    expect(edited.originalPath, 'Trip/.quark-originals/beach.jpg');
  });
}
