import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/upload_batch.dart';
import 'package:quark/utils/error_text.dart';

/// #5388: a save can name the copy it started from, and a refusal reaches the
/// caller as a 412.
void main() {
  final base = 'ab' * 32;
  late List<Uri> requests;
  late http.Response answer;

  setUp(() {
    requests = [];
    answer = http.Response('{"paths":["docs/a.qdoc"]}', 200);
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request.url);
      return answer;
    });
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  Future<List<String>> save({String? baseSha256}) => FilesService.uploadBytes(
    'docs',
    'a.qdoc',
    const [1],
    overwrite: true,
    baseSha256: baseSha256,
  );

  test('a save sends the hash of the copy it started from', () async {
    expect(await save(baseSha256: base), ['docs/a.qdoc']);

    expect(requests.single.path, '$apiBasePath/files/upload/docs');
    expect(requests.single.queryParameters, {
      'overwrite': 'true',
      'baseSha256': base,
    });
  });

  test('a save without one sends no parameter for it', () async {
    await save();

    expect(requests.single.queryParameters, {'overwrite': 'true'});
  });

  test('a refused save throws an ApiException with status 412', () async {
    answer = http.Response('{"error":"changed","landed":[]}', 412);

    await expectLater(
      save(baseSha256: base),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 412)
            .having(
              (e) => e is UploadBatchFailure ? e.landed : null,
              'landed',
              isEmpty,
            ),
      ),
    );
    expect(requests, hasLength(1), reason: 'a 412 is not retried');
  });
}
