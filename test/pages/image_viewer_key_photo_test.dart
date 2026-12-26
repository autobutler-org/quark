// cspell:words MVIMG

import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/widgets/image_viewer/key_photo_layer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4159: a Live Photo's key photo shows over its still, and More options
/// offers Choose key photo for a Live Photo and nothing else.
void main() {
  // 64x64 solid PNG: the viewer needs real bytes to decode.
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );

  useFakeQuark();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(WidgetTester tester, Map<String, Object> extra) async {
    answerWith((request) {
      if (request.url.path == '$apiBasePath/photos/metadata') {
        return http.Response(
          jsonEncode({
            'fileName': 'MVIMG_1.png',
            'fileSize': bytes.length,
            'mtime': 1700000000,
            'width': 64,
            'height': 64,
            'albums': <Object>[],
            ...extra,
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });
    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'MVIMG_1.png',
          relPath: 'Trip/MVIMG_1.png',
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  const live = {'livePhotoVideoPath': 'Trip/MVIMG_1.mov'};

  testWidgets('a chosen key photo is drawn from the preview it names', (
    tester,
  ) async {
    await open(tester, {
      ...live,
      'keyFrame': {
        'offsetMs': 1200,
        'shared': true,
        'mine': false,
        'version': 'ab12',
        'needsImage': false,
      },
    });

    final layer = tester.widget<KeyPhotoLayer>(find.byType(KeyPhotoLayer));
    expect(layer.image, isNotNull);
    expect(layer.image.toString(), contains('v=1700000000.0.kab12'));
    expect(layer.image.toString(), contains('size=preview'));
  });

  testWidgets('a Live Photo with no key photo shows its still', (tester) async {
    await open(tester, live);

    final layer = tester.widget<KeyPhotoLayer>(find.byType(KeyPhotoLayer));
    expect(layer.image, isNull);
  });

  testWidgets('only a Live Photo offers Choose key photo', (tester) async {
    await open(tester, live);
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Choose key photo'), findsOneWidget);
  });

  testWidgets('a plain photo does not offer Choose key photo', (tester) async {
    await open(tester, const {});
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Choose key photo'), findsNothing);
  });
}
