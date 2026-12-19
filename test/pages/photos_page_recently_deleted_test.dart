import 'dart:convert';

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
import 'package:quark/pages/photos_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/photos/photo_folders_note.dart';
import 'package:quark/widgets/photos/photos_bar_bottom.dart';
import 'package:quark/widgets/photos/photos_search_bar.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/reconnecting_events.dart';
import '../support/tap_target_guidelines.dart';

StorageDevice _device(String serial, {bool internal = false}) => StorageDevice(
  name: serial.isEmpty ? 'Internal' : serial,
  devicePath: '/dev/$serial',
  mountPoint: '/mnt/$serial',
  fileSystem: 'ext4',
  totalBytes: 1,
  usedBytes: 0,
  availableBytes: 1,
  isInternal: internal,
  isEnabled: true,
  serial: serial,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    AppSettings.instance.demoMode.value = false;
  });

  ({
    PhotosController controller,
    RecentlyDeletedController deleted,
    int Function() trashLoads,
  })
  buildControllers({
    bool folderFilter = false,
    List<StorageDevice>? devices,
    List<wire.PhotoItem>? photos,
  }) {
    var trashRefreshCount = 0;
    final photoList =
        photos ??
        const [
          wire.PhotoItem(
            relPath: 'camera/a.jpg',
            fileName: 'a.jpg',
            size: 1,
            mtime: 100,
            serial: '',
          ),
        ];
    final controller = PhotosController(
      isWeb: true,
      isAdmin: () => true,
      listCache: PhotosListCache(scope: () => 'recently-deleted-test'),
      albumsCache: AlbumsCache(scope: () => 'recently-deleted-test'),
      activeHost: () => 'https://quark.local',
      listAlbums: ({bool tree = false}) async => const [],
      listFavoriteKeys: () async => <String>{},
      listDevices: () async => devices ?? [_device('', internal: true)],
      deleteFile: (rootDir, fileName, {deviceSerial}) async {},
      deleteFiles: (filePaths, {rootDir, deviceSerial}) async {},
      getPhotos:
          ({
            int offset = 0,
            int limit = 50,
            String? serial,
            PhotoSortField sort = PhotoSortField.added,
            PhotoSortOrder order = PhotoSortOrder.desc,
            PhotoFilter filter = PhotoFilter.none,
          }) async => wire.PaginatedPhotosResponse(
            photos: photoList,
            total: photoList.length,
            offset: offset,
            limit: limit,
            folderFilter: folderFilter,
          ),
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
    final deleted = RecentlyDeletedController(
      listDevices: () async => [_device('', internal: true)],
      listPhotos: (serial) async {
        trashRefreshCount++;
        return const [];
      },
    );
    return (
      controller: controller,
      deleted: deleted,
      trashLoads: () => trashRefreshCount,
    );
  }

  Future<void> pumpPhotosPage(
    WidgetTester tester, {
    required PhotosController controller,
    required RecentlyDeletedController deleted,
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    final router = GoRouter(
      initialLocation: AppRoutes.photos,
      routes: [
        GoRoute(
          path: AppRoutes.photos,
          builder: (_, state) => PhotosPage(
            album: state.uri.queryParameters['album'],
            controller: controller,
            recentlyDeleted: deleted,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('trash_changed event refreshes Recently deleted', (tester) async {
    final (:controller, :deleted, :trashLoads) = buildControllers();
    final events = ReconnectingEvents();
    await events.start();
    addTearDown(events.stop);

    await pumpPhotosPage(tester, controller: controller, deleted: deleted);
    final before = trashLoads();
    expect(before, greaterThan(0));

    events.send(jsonEncode({'kind': 'trash_changed', 'path': ''}));
    await tester.pump(const Duration(milliseconds: 50));

    expect(trashLoads(), before + 1);
  });

  testWidgets('deleting a photo selection refreshes Recently deleted', (
    tester,
  ) async {
    final (:controller, :deleted, :trashLoads) = buildControllers();
    await pumpPhotosPage(tester, controller: controller, deleted: deleted);
    final before = trashLoads();
    expect(before, greaterThan(0));

    controller.enterSelectionMode();
    controller.toggleSelection(controller.photos.single.id);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('photo_selection_delete')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(
      find.byKey(const ValueKey('photo_selection_delete_confirm')),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(trashLoads(), before + 1);
  });

  testWidgets('deleting a single photo refreshes Recently deleted', (
    tester,
  ) async {
    final (:controller, :deleted, :trashLoads) = buildControllers();
    await pumpPhotosPage(tester, controller: controller, deleted: deleted);
    final before = trashLoads();
    expect(before, greaterThan(0));

    await tester.tap(
      find.byKey(ValueKey('photo_tile_menu_${controller.photos.single.id}')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library_photo_action_delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm_action_confirm')));
    await tester.pumpAndSettle();

    expect(trashLoads(), before + 1);
  });

  testWidgets(
    'library-only controls are gated while showing Recently deleted',
    (tester) async {
      final (:controller, :deleted, trashLoads: _) = buildControllers(
        folderFilter: true,
        devices: [_device('', internal: true), _device('usb1')],
      );
      await pumpPhotosPage(
        tester,
        controller: controller,
        deleted: deleted,
        size: narrowViewport,
      );

      // In the library on a phone, upload-to-device, slideshow, drop zone,
      // folder filter note, and search bar are available.
      await tester.tap(find.byKey(const ValueKey('photos_search')));
      await tester.pump();
      expect(find.byType(PhotosSearchBar), findsOneWidget);
      expect(find.byType(PhotoFoldersNote), findsOneWidget);
      expect(
        tester.widget<UploadDropZone>(find.byType(UploadDropZone)).enabled,
        isTrue,
      );
      final libraryBar = tester.widget<PhotosBarBottom>(
        find.byType(PhotosBarBottom),
      );
      expect(libraryBar.onUploadToDevice, isNotNull);
      expect(libraryBar.onSlideshow, isNotNull);

      // Open the library picker and switch to Recently deleted.
      await tester.tap(find.byKey(const ValueKey('photos_library_picker')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Recently deleted'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(controller.smartAlbum, SmartAlbum.recentlyDeleted);
      expect(find.byType(PhotosSearchBar), findsNothing);
      expect(find.byType(PhotoFoldersNote), findsNothing);
      expect(
        tester.widget<UploadDropZone>(find.byType(UploadDropZone)).enabled,
        isFalse,
      );
      final deletedBar = tester.widget<PhotosBarBottom>(
        find.byType(PhotosBarBottom),
      );
      expect(deletedBar.onUploadToDevice, isNull);
      expect(deletedBar.onSlideshow, isNull);

      // Switching back to the library keeps search closed.
      controller.showSmartAlbum(null);
      await tester.pump();
      expect(find.byType(PhotosSearchBar), findsNothing);
    },
  );
}
