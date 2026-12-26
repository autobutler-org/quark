import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/photo_hashes_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// What phone backup sends the Quark (#4162): the known-hashes question
/// (#4161) and an upload session that carries the file's hash (#4160).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('asks which hashes are known and reads the answer', () async {
    answer(200, {
      'known': ['bbb'],
    });

    final known = await PhotoHashesService.knownHashes(['aaa', 'bbb']);

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/photos/known-hashes');
    expect(jsonDecode(requests.single.body), {
      'hashes': ['aaa', 'bbb'],
    });
    expect(known, {'bbb'});
  });

  test('asks nothing about no hashes', () async {
    expect(await PhotoHashesService.knownHashes(const []), isEmpty);
    expect(requests, isEmpty);
  });

  test('a refusal is an ApiException', () async {
    answer(400, {'error': 'invalid hashes'});

    expect(
      PhotoHashesService.knownHashes(['aaa']),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 400)),
    );
  });

  test('a session carries the hash only when there is one', () async {
    answer(200, {'sessionId': 'abc', 'offset': 0});

    await ResumableUploadService.instance.createSession(
      rootDir: 'users/ada/Phone backup/Pixel 8/2024/03',
      fileName: 'IMG_0001.HEIC',
      totalSize: 10,
      conflict: UploadConflictChoice.keepBoth,
      sha256: 'abc123',
    );
    await ResumableUploadService.instance.createSession(
      rootDir: 'users/ada',
      fileName: 'notes.txt',
      totalSize: 10,
    );

    final checked = jsonDecode(requests.first.body) as Map<String, dynamic>;
    expect(checked['sha256'], 'abc123');
    expect(checked['keepBoth'], isTrue);
    expect(checked['overwrite'], isFalse);
    final plain = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(plain.containsKey('sha256'), isFalse);
  });
}
