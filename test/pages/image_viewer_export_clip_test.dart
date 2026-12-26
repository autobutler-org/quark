// cspell:words MVIMG

import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4520: More options offers Export clip… exactly when the Quark can export
/// one: a clip beside the photo, or a video embedded in it that is still in
/// the file. A plain photo, or a motion photo whose video was stripped,
/// offers nothing to export.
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

  Future<void> openMenu(WidgetTester tester, Map<String, Object> moving) async {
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
            ...moving,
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
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
  }

  final cases = <String, (Map<String, Object>, bool)>{
    'a plain photo': (const {}, false),
    'a clip beside the photo': (
      const {'livePhotoVideoPath': 'Trip/MVIMG_1.mov'},
      true,
    ),
    'a motion photo': (
      const {
        'motionVideo': {'size': 900, 'durationMs': 1500, 'videoCodec': 'h264'},
      },
      true,
    ),
    'a motion photo the Quark cannot play': (
      const {
        'motionVideo': {'size': 900, 'reason': 'unsupported_format'},
      },
      true,
    ),
    'a motion photo whose video was stripped': (
      const {
        'motionVideo': {'size': 0, 'reason': 'missing'},
      },
      false,
    ),
  };
  for (final MapEntry(key: name, value: (moving, offered)) in cases.entries) {
    testWidgets('$name ${offered ? 'offers' : 'does not offer'} Export clip', (
      tester,
    ) async {
      await openMenu(tester, moving);

      expect(find.text('Download'), findsOneWidget);
      expect(
        find.text('Export clip…'),
        offered ? findsOneWidget : findsNothing,
      );
    });
  }
}
