import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/photo_adjust_page.dart';
import 'package:quark/pages/photo_geometry_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4206: the viewer's Edit opens the perspective and lens editor as a tab, and
/// a save over the photo shows the edited photo in its place.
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
    answerWith((request) {
      switch (request.url.path) {
        case '$apiBasePath/photos/metadata':
          return http.Response(
            jsonEncode({
              'fileName': 'beach.png',
              'fileSize': bytes.length,
              'mtime': 1700000000,
              'width': 64,
              'height': 64,
              'albums': <Object>[],
            }),
            200,
          );
        case '$apiBasePath/photos/edit/geometry':
          return http.Response(jsonEncode({'relPath': 'Trip/beach.png'}), 200);
      }
      return http.Response.bytes(bytes, 200);
    });
  });

  testWidgets('the Straighten tab edits and saves over the photo', (
    tester,
  ) async {
    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'beach.png',
          relPath: 'Trip/beach.png',
          serial: 'USB1',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_viewer_action_edit')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(PhotoAdjustPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_edit_tab_straighten')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(PhotoGeometryPage), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('photo_geometry_vertical')),
      const Offset(60, 0),
    );
    // The Quark draws the preview, which decodes off the fake clock: wait
    // until the edit's preview has been asked for and is on screen, which
    // is when Save turns on.
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      final previews = requests.where(
        (r) => r.url.path == '$apiBasePath/photos/edit/geometry/preview',
      );
      if (previews.length >= 2 &&
          find
              .byKey(const ValueKey('photo_geometry_canvas_updating'))
              .evaluate()
              .isEmpty) {
        break;
      }
    }
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final save = requests.singleWhere(
      (r) => r.url.path == '$apiBasePath/photos/edit/geometry',
    );
    final body = jsonDecode(save.body) as Map<String, dynamic>;
    expect(body['relPath'], 'Trip/beach.png');
    expect(body['serial'], 'USB1');
    expect(body['mode'], 'replace');
    expect((body['geometry'] as Map)['vertical'], greaterThan(0));
    expect(find.byType(PhotoGeometryPage), findsNothing);
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('the Straighten tab applies matched lensProfile automatically', (
    tester,
  ) async {
    final profileJson = <String, Object?>{
      'name': 'Canon EF 16-35mm f/2.8L USM',
      'distortion': {
        'model': 'ptlens',
        'a': 0.016,
        'b': -0.032,
        'c': -0.028,
        'scale': 1.8027756377319946,
      },
    };
    answerWith((request) {
      switch (request.url.path) {
        case '$apiBasePath/photos/metadata':
          return http.Response(
            jsonEncode({
              'fileName': 'beach.png',
              'fileSize': bytes.length,
              'mtime': 1700000000,
              'width': 64,
              'height': 64,
              'albums': <Object>[],
              'lensProfile': profileJson,
            }),
            200,
          );
        case '$apiBasePath/photos/edit/geometry':
          return http.Response(jsonEncode({'relPath': 'Trip/beach.png'}), 200);
      }
      return http.Response.bytes(bytes, 200);
    });

    setViewport(tester, const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: ImageViewerPage(
          bytes: bytes,
          name: 'beach.png',
          relPath: 'Trip/beach.png',
          serial: 'USB1',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_viewer_action_edit')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const ValueKey('photo_edit_tab_straighten')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      final previews = requests.where(
        (r) => r.url.path == '$apiBasePath/photos/edit/geometry/preview',
      );
      if (previews.isNotEmpty &&
          find
              .byKey(const ValueKey('photo_geometry_canvas_updating'))
              .evaluate()
              .isEmpty) {
        break;
      }
    }
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('photo_geometry_tool_lens')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('photo_geometry_auto_lens')),
      findsOneWidget,
    );
    expect(find.text('Canon EF 16-35mm f/2.8L USM'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final save = requests.singleWhere(
      (r) => r.url.path == '$apiBasePath/photos/edit/geometry',
    );
    final body = jsonDecode(save.body) as Map<String, dynamic>;
    expect((body['geometry'] as Map)['lensProfile'], profileJson);
  });
}
