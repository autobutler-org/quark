import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #4163: a photo an edit was saved over offers Revert to original and
/// Download original; one never edited offers neither.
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
  const originalPath = 'Trip/.quark-originals/beach.png';

  useFakeQuark();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // A revert drops the photo's cached thumbnails.
    ThumbnailCacheManager.instance = FakeThumbnailStore.of(bytes);
  });
  tearDown(() => saveViewedFile = FilesService.saveFile);

  /// A Quark holding Trip/beach.png, edited until it is reverted.
  void fakeQuark({required bool edited}) {
    var isEdited = edited;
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
              'originalPath': ?(isEdited ? originalPath : null),
            }),
            200,
          );
        case '$apiBasePath/photos/edit/revert':
          isEdited = false;
          return http.Response('{}', 200);
        case '$apiBasePath/files/download':
          return http.Response.bytes(bytes, 200);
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
          serial: 'USB1',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
  }

  testWidgets('a photo never edited offers neither', (tester) async {
    fakeQuark(edited: false);
    await openMenu(tester);

    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Revert to original'), findsNothing);
    expect(find.text('Download original'), findsNothing);
  });

  testWidgets('Revert to original asks, reverts and drops the entry', (
    tester,
  ) async {
    fakeQuark(edited: true);
    await openMenu(tester);

    await tester.tap(find.text('Revert to original'));
    await tester.pumpAndSettle();
    expect(find.text('Revert to original?'), findsOneWidget);
    expect(
      requests.where((r) => r.url.path == '$apiBasePath/photos/edit/revert'),
      isEmpty,
    );

    await tester.tap(find.byKey(const ValueKey('photo_revert_confirm')));
    await tester.pumpAndSettle();

    final revert = requests.singleWhere(
      (r) => r.url.path == '$apiBasePath/photos/edit/revert',
    );
    expect(jsonDecode(revert.body), {
      'relPath': 'Trip/beach.png',
      'serial': 'USB1',
    });
    expect(find.text('Reverted to the original'), findsOneWidget);

    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Revert to original'), findsNothing);
  });

  testWidgets('canceling the confirmation reverts nothing', (tester) async {
    fakeQuark(edited: true);
    await openMenu(tester);

    await tester.tap(find.text('Revert to original'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_revert_cancel')));
    await tester.pumpAndSettle();

    expect(
      requests.where((r) => r.url.path == '$apiBasePath/photos/edit/revert'),
      isEmpty,
    );
  });

  testWidgets('Download original saves the kept file under the photo name', (
    tester,
  ) async {
    final saves = <(String, String?, String?)>[];
    saveViewedFile = (path, {serial, fileName, strip}) async {
      saves.add((path, serial, fileName));
      return (savedAt: '/home/me/$fileName', locationKept: false);
    };
    fakeQuark(edited: true);
    await openMenu(tester);

    await tester.tap(find.text('Download original'));
    await tester.pumpAndSettle();

    expect(saves, [(originalPath, 'USB1', 'beach.png')]);
  });
}
