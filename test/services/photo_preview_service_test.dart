import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/photo_preview_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The viewer's preview is the thumbnails endpoint's `preview` size (#4220).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('asks for the preview size of the photo on its drive', () async {
    answerBytes(200, [1, 2, 3]);
    final bytes = await PhotoPreviewService.downloadPreviewBytes(
      'Trips/a b.jpg',
      serial: 'sd1',
    );
    expect(bytes, [1, 2, 3]);
    final requested = requests.single.url;
    expect(requested.path, '$apiBasePath/thumbnails/Trips/a%20b.jpg');
    expect(requested.queryParameters['size'], 'preview');
    expect(requested.queryParameters['serial'], 'sd1');
  });

  test('a photo the Quark cannot preview is an ApiException', () async {
    answerBytes(404, []);
    await expectLater(
      PhotoPreviewService.downloadPreviewBytes('a.heic'),
      throwsA(
        isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
      ),
    );
  });
}
