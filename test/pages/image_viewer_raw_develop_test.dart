import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/raw_develop_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/pump.dart';
import '../support/test_images.dart';

void main() {
  useFakeQuark();

  testWidgets(
    'saving a RAW recipe refreshes ImageViewerPage, evicts thumbnails, and marks list changed',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final initialBytes = Uint8List.fromList(testPng64);
      final developedBytes = Uint8List.fromList([
        0x89,
        0x50,
        0x4e,
        0x47,
        0x0d,
        0x0a,
        0x1a,
        0x0a,
        0x00,
        0x00,
        0x00,
        0x0d,
        0x49,
        0x48,
        0x44,
        0x52,
        0x00,
        0x00,
        0x00,
        0x01,
        0x00,
        0x00,
        0x00,
        0x01,
        0x08,
        0x02,
        0x00,
        0x00,
        0x00,
        0x90,
        0x77,
        0x53,
        0xde,
        0x00,
        0x00,
        0x00,
        0x0c,
        0x49,
        0x44,
        0x41,
        0x54,
        0x08,
        0xd7,
        0x63,
        0xf8,
        0xcf,
        0xc0,
        0x00,
        0x00,
        0x03,
        0x01,
        0x01,
        0x00,
        0x18,
        0xdd,
        0x8d,
        0xb0,
        0x00,
        0x00,
        0x00,
        0x00,
        0x49,
        0x45,
        0x4e,
        0x44,
        0xae,
        0x42,
        0x60,
        0x82,
      ]);
      final thumbs = FakeThumbnailStore.of(initialBytes);
      ThumbnailCacheManager.instance = thumbs;

      var recipeSaved = false;
      var fullImageFetches = 0;

      answerWith((request) {
        switch (request.url.path) {
          case '$apiBasePath/photos/metadata':
            return http.Response(
              jsonEncode({
                'fileName': 'lake.dng',
                'fileSize': initialBytes.length,
                'mtime': 1700000000,
                'width': 64,
                'height': 64,
                'albums': <Object>[],
              }),
              200,
            );
          case '$apiBasePath/photos/edit/raw-develop':
            if (request.method == 'PUT') {
              recipeSaved = true;
              return http.Response(
                jsonEncode({
                  'hasRecipe': true,
                  'recipe': {'exposure': 0.75},
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'hasRecipe': recipeSaved,
                'recipe': recipeSaved ? {'exposure': 0.75} : <String, Object>{},
                'decoder': 'preview',
              }),
              200,
            );
          case '$apiBasePath/photos/edit/raw-develop/auto':
            return http.Response(
              jsonEncode({
                'recipe': {'exposure': 0.75},
                'source': 'preview',
              }),
              200,
            );
          case '$apiBasePath/photos/edit/raw-develop/preview':
            return http.Response.bytes(developedBytes, 200);
          case '$apiBasePath/files/download':
            fullImageFetches++;
            return http.Response.bytes(
              recipeSaved ? developedBytes : initialBytes,
              200,
            );
        }
        return http.Response('{}', 200);
      });

      bool? viewerChanged;
      await pumpApp(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              viewerChanged = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => ImageViewerPage(
                    bytes: initialBytes,
                    name: 'lake.dng',
                    relPath: 'Trip/lake.dng',
                    serial: 'USB1',
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
        size: wideViewport,
        brightness: Brightness.light,
        scaffold: true,
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Open the editor on the RAW photo: starts on RawDevelopPage.
      await tester.tap(find.byKey(const ValueKey('image_viewer_edit')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(RawDevelopPage), findsOneWidget);

      // Apply Auto and tap Save.
      await tester.tap(find.byKey(const ValueKey('raw_develop_auto')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
      await tester.pumpAndSettle();

      expect(recipeSaved, isTrue);
      expect(find.byType(RawDevelopPage), findsNothing);
      expect(
        fullImageFetches,
        greaterThanOrEqualTo(1),
        reason: 'ImageViewerPage should reload the developed photo after Save',
      );
      expect(
        thumbs.removed,
        isNotEmpty,
        reason: 'Stale thumbnails should be evicted after saving a RAW recipe',
      );

      final currentPhoto = tester.widget<CurrentPhoto>(
        find.byType(CurrentPhoto),
      );
      expect(currentPhoto.bytes, equals(developedBytes));
      expect(currentPhoto.bytes, isNot(equals(initialBytes)));

      final downloadReq = requests.lastWhere(
        (r) => r.url.path == '$apiBasePath/files/download',
      );
      expect(downloadReq.url.queryParameters['format'], 'jpeg');
      expect(downloadReq.url.queryParameters['filePath'], 'Trip/lake.dng');

      // Close ImageViewerPage and verify it signals the grid to refresh.
      await tester.tap(find.byKey(const ValueKey('image_viewer_close')));
      await tester.pumpAndSettle();
      expect(viewerChanged, isTrue);
    },
  );
}
