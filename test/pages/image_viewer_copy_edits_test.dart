import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/photo_edit_clipboard.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4656: a photo an adjust save went over offers Copy edits in the viewer,
/// from the adjustments the Quark kept beside it, so they survive a reload.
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
  // What GET /photos/metadata sends: a slider, a level, a curve and a band.
  const saved = <String, dynamic>{
    'shadows': 0.25,
    'tint': -0.1,
    'levels': {
      'red': {'black': 0.02, 'white': 0.97, 'gamma': 1.1},
    },
    'curves': {
      'rgb': [
        {'x': 0, 'y': 0.05},
        {'x': 1, 'y': 1},
      ],
    },
    'hsl': {
      'orange': {'hue': 0, 'saturation': 0.3, 'luminance': 0},
    },
  };

  useFakeQuark();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
    PhotoEditClipboard.instance.value = null;
  });
  tearDown(() => PhotoEditClipboard.instance.value = null);

  /// A Quark holding Trip/beach.png, with [adjustments] recorded beside it.
  void fakeQuark({Map<String, dynamic>? adjustments}) {
    answerWith((request) {
      if (request.url.path == '$apiBasePath/photos/metadata') {
        return http.Response(
          jsonEncode({
            'fileName': 'beach.png',
            'fileSize': bytes.length,
            'mtime': 1700000000,
            'width': 64,
            'height': 64,
            'albums': <Object>[],
            'originalPath': 'Trip/.quark-originals/beach.png',
            'editAdjustments': ?adjustments,
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });
  }

  Future<void> openMenu(WidgetTester tester) async {
    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'beach.png',
          relPath: 'Trip/beach.png',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
  }

  testWidgets('Copy edits copies the adjustments the Quark kept', (
    tester,
  ) async {
    fakeQuark(adjustments: saved);
    await openMenu(tester);

    await tester.tap(
      find.byKey(const ValueKey('image_viewer_more_copy_edits')),
    );
    await tester.pumpAndSettle();

    expect(PhotoEditClipboard.instance.value, PhotoAdjustments.fromJson(saved));
    expect(PhotoEditClipboard.instance.value!.toJson()['shadows'], 0.25);
    expect(find.text(PhotoEditClipboard.copiedMessage), findsOneWidget);
  });

  testWidgets('a photo edited some other way offers no Copy edits', (
    tester,
  ) async {
    fakeQuark();
    await openMenu(tester);

    expect(find.text('Revert to original'), findsOneWidget);
    expect(find.text('Copy edits'), findsNothing);
  });
}
