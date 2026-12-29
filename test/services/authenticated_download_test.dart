import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// A client that answers from the test rather than the network.
class _StubClient extends http.BaseClient {
  _StubClient(this._respond);

  final http.StreamedResponse Function(http.BaseRequest request) _respond;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      _respond(request);
}

class _TestService with AuthenticatedService {
  _TestService(this._client);

  final http.Client _client;

  @override
  http.Client get httpClient => _client;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The download lands on disk byte-exact with its headers reachable (#1723).
  test('streams the body to a file and keeps the headers', () async {
    final payload = List<int>.generate(512 * 1024, (i) => i % 256);
    final service = _TestService(
      _StubClient(
        (_) => http.StreamedResponse(
          // Delivered in pieces, so a body that never fits one chunk is
          // covered — the whole point of streaming it.
          Stream.fromIterable([
            payload.sublist(0, 100 * 1024),
            payload.sublist(100 * 1024),
          ]),
          200,
          headers: {'content-disposition': 'inline; filename=report.bin'},
        ),
      ),
    );

    final downloaded = await service.authenticatedDownload(
      Uri.parse('https://quark.local$apiBasePath/files/download'),
    );

    try {
      expect(
        await File(downloaded.path).readAsBytes(),
        equals(payload),
        reason: 'the file on disk must match the response body exactly',
      );
      expect(
        downloaded.headers['content-disposition'],
        contains('report.bin'),
        reason: 'the caller resolves the save name from these headers',
      );
    } finally {
      await downloaded.delete();
    }

    expect(
      await File(downloaded.path).exists(),
      isFalse,
      reason: 'delete() must clean up the temp file',
    );
  });

  test('reports progress, and a download that stops leaves nothing', () async {
    final temp = await Directory.systemTemp.createTemp('download_test_');
    addTearDown(() => temp.delete(recursive: true));
    final service = _TestService(
      _StubClient(
        (_) => http.StreamedResponse(
          () async* {
            yield [1, 2, 3];
            throw http.RequestAbortedException();
          }(),
          200,
          contentLength: 9,
        ),
      ),
    );
    final progress = <(int, int?)>[];

    await IOOverrides.runZoned(
      () => expectLater(
        service.authenticatedDownload(
          Uri.parse('https://quark.local/big'),
          onProgress: (received, total) => progress.add((received, total)),
        ),
        throwsA(isA<http.RequestAbortedException>()),
      ),
      getSystemTempDirectory: () => temp,
    );

    expect(progress, [(0, 9), (3, 9)]);
    expect(temp.listSync(), isEmpty);
  });

  /// A failed download must surface as an ApiException rather than a temp file
  /// holding an error body.
  test('throws on a non-success status', () async {
    final service = _TestService(
      _StubClient((_) => http.StreamedResponse(const Stream.empty(), 404)),
    );

    await expectLater(
      service.authenticatedDownload(Uri.parse('https://quark.local/missing')),
      throwsA(isA<ApiException>()),
    );
  });
}
