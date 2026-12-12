import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/look_back_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/look_back.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #3497 on the Photos page: the look-back row sits above the library's
/// grid, opens its photos in the viewer, and drops a dismissed one.
void main() {
  // 64x64 solid PNG, which the viewer can decode.
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );
  final sample = Uri(
    scheme: DemoPhotosService.assetScheme,
    path: '${DemoPhotosService.assetDir}/aurora.jpg',
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  wire.PhotoItem item(String name) => wire.PhotoItem(
    relPath: 'camera/$name',
    fileName: name,
    size: 1,
    mtime: 0,
    serial: 'sd1',
  );

  testWidgets('the look-back shows above the library, opens a photo and '
      'drops a dismissed one', (tester) async {
    setViewport(tester, const Size(1280, 800));
    final dismissed = <String>[];
    final controller = PhotosController(
      isWeb: true,
      listCache: PhotosListCache(),
      albumsCache: AlbumsCache(),
      activeHost: () => 'https://quark.local',
      getPhotos:
          ({
            int offset = 0,
            int limit = 50,
            String? serial,
            PhotoSortField sort = PhotoSortField.added,
            PhotoSortOrder order = PhotoSortOrder.desc,
            PhotoFilter filter = PhotoFilter.none,
          }) async => wire.PaginatedPhotosResponse(
            photos: [item('now.jpg')],
            total: 1,
            offset: offset,
            limit: limit,
          ),
      listFavoriteKeys: () async => {},
      listAlbums: ({bool tree = false}) async => [],
      downloadFileBytes: (path, {String? serial, String? fileName}) async =>
          bytes,
      thumbnailUrl: (path, {String? serial, String? size}) => sample,
      searchFiles: null,
    );
    final lookBack = LookBackController(
      getLookBack: () async => LookBackResponse(
        enabled: true,
        photos: [
          LookBackPhoto(photo: item('then.jpg'), yearsAgo: 1, sameDay: true),
          LookBackPhoto(photo: item('long-ago.jpg'), yearsAgo: 4),
        ],
      ),
      dismissPhoto: ({required relPath, serial = ''}) async =>
          dismissed.add(relPath),
      downloadFileBytes: (path, {serial}) async => bytes,
      thumbnailUrl: (path, {serial}) => sample,
    );

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PhotosPage(controller: controller, lookBack: lookBack),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();

    expect(find.byType(LookBackStrip), findsOneWidget);
    expect(find.text('1 year ago'), findsOneWidget);
    expect(find.text('4 years ago'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('look_back_dismiss_sd1:camera/long-ago.jpg')),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(dismissed, ['camera/long-ago.jpg']);
    expect(find.text('4 years ago'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('look_back_photo_sd1:camera/then.jpg')),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await settle(tester);
    expect(find.byType(ImageViewerPage), findsOneWidget);
  });

  testWidgets('a look-back with nothing in it leaves no row', (tester) async {
    setViewport(tester, const Size(1280, 800));
    final lookBack = LookBackController(
      getLookBack: () async =>
          const LookBackResponse(enabled: false, photos: []),
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PhotosPage(
            controller: PhotosController.demo(),
            lookBack: lookBack,
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();

    expect(find.byType(LookBackStrip), findsNothing);
  });
}
