import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/controllers/recently_deleted_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/router.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart';

/// The household's shared library in Photos (#4181): its view beside All
/// photos, and moving photos into it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  wire.PhotoItem photo(String name) => wire.PhotoItem(
    relPath: 'camera/$name',
    fileName: name,
    size: 1,
    mtime: 100,
    serial: '',
  );

  /// The Quark's library is empty, and it skips `b.jpg`.
  PhotosController controller(SharedLibrary library) => PhotosController(
    isWeb: true,
    countDevices: false,
    listCache: PhotosListCache(scope: () => 'shared-library-test'),
    albumsCache: AlbumsCache(scope: () => 'shared-library-test'),
    activeHost: () => 'https://quark.local',
    listAlbums: ({bool tree = false}) async => const [],
    listFavoriteKeys: () async => <String>{},
    getSharedLibrary: () async => library,
    moveShared: ({required add, required photos}) async => (
      moved: [
        for (final p in photos)
          if (p.relPath != 'camera/b.jpg') p,
      ],
      skipped: [
        for (final p in photos)
          if (p.relPath == 'camera/b.jpg')
            (serial: '', relPath: p.relPath, reason: 'read_only'),
      ],
    ),
    getPhotos:
        ({
          int offset = 0,
          int limit = 50,
          String? serial,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          final photos = [
            if (!filter.shared) ...[photo('a.jpg'), photo('b.jpg')],
          ];
          return wire.PaginatedPhotosResponse(
            photos: photos,
            total: photos.length,
            offset: offset,
            limit: limit,
          );
        },
    getRecentPhotos:
        ({
          int offset = 0,
          int limit = 50,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => wire.PaginatedPhotosResponse(
          photos: const [],
          total: 0,
          offset: offset,
          limit: limit,
        ),
    loadDeviceAssets: () async => const [],
  );

  Future<PhotosController> pump(
    WidgetTester tester, {
    SharedLibrary library = const SharedLibrary(
      path: 'groups/everyone/Shared library',
    ),
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    final c = controller(library);
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: GoRouter(
          initialLocation: AppRoutes.photos,
          routes: [
            GoRoute(
              path: AppRoutes.photos,
              builder: (_, state) => PhotosPage(
                album: state.uri.queryParameters['album'],
                controller: c,
                recentlyDeleted: RecentlyDeletedController(
                  listDevices: () async => const [],
                  listPhotos: (_) async => const [],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  final row = find.byKey(const ValueKey('album_sidebar_shared_library'));

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('its row opens it, and an empty one says how to fill it '
        '(${size.width.toInt()} wide)', (tester) async {
      final c = await pump(tester, size: size);
      if (size == narrowViewport) {
        await tester.tap(find.byKey(const ValueKey('photos_library_picker')));
        await tester.pumpAndSettle();
      }

      await tester.tap(row);
      await tester.pumpAndSettle();

      expect(c.smartAlbum, SmartAlbum.sharedLibrary);
      expect(find.text('No photos in the shared library yet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('with no shared library there is no row and no action', (
    tester,
  ) async {
    final c = await pump(tester, library: const SharedLibrary.off());
    expect(row, findsNothing);

    c
      ..enterSelectionMode()
      ..selectAll();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('photo_selection_shared_library_add')),
      findsNothing,
    );
  });

  testWidgets('adding a selection says which photos stayed and why', (
    tester,
  ) async {
    final c = await pump(tester, size: narrowViewport);
    c
      ..enterSelectionMode()
      ..selectAll();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('photo_selection_more')));
    await tester.pumpAndSettle();
    final add = find.byKey(
      const ValueKey('photo_selection_shared_library_add'),
    );
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();

    expect(
      find.text(
        "Couldn't add 1 of 2 photos to the shared library. "
        'You can only move photos you have permission to change.',
      ),
      findsOneWidget,
    );
    expect(c.selectedIds, {':camera/b.jpg'});
  });

  testWidgets("a photo's menu adds it", (tester) async {
    await pump(tester);

    await tester.tap(
      find.byKey(const ValueKey('photo_tile_menu_:camera/a.jpg')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('library_photo_action_shared_library')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Added 1 photo to the shared library'), findsOneWidget);
  });
}
