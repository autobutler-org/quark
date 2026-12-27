import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/look_back_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/controllers/recently_deleted_controller.dart';
import 'package:quark/models/look_back.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/widgets/photos/photo_folders_note.dart';
import 'package:quark/widgets/photos/photos_bar_bottom.dart';
import 'package:quark/widgets/photos/photos_search_bar.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_thumbnail_store.dart';
import '../support/platform_channels.dart';
import '../support/pump.dart';
import '../support/reconnecting_events.dart';
import '../support/test_images.dart';

/// A Quark with three photos and one album, "Trips", whose count is the
/// number of photos in it, as the Quark counts.
class _FakeQuark {
  final Map<int, List<String>> albumFiles = {
    1: ['camera/0.jpg'],
  };

  PhotoAlbum _trips() => PhotoAlbum(
    id: 1,
    name: 'Trips',
    createdAt: DateTime(2024),
    updatedAt: DateTime(2024),
    itemCount: albumFiles[1]!.length,
  );

  PhotosController controller(Uint8List bytes) => PhotosController(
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
          photos: [
            for (var i = 0; i < 3; i++)
              wire.PhotoItem(
                relPath: 'camera/$i.jpg',
                fileName: '$i.jpg',
                size: 1,
                mtime: 0,
                serial: 'sd1',
              ),
          ],
          total: 3,
          offset: 0,
          limit: limit,
        ),
    listFavoriteKeys: () async => {},
    listAlbums: ({bool tree = false}) async => [_trips()],
    listAlbumItems:
        (
          albumId, {
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => [
          for (final (i, path) in (albumFiles[albumId] ?? const []).indexed)
            PhotoAlbumItem(
              id: i,
              albumId: albumId,
              deviceSerial: 'sd1',
              relPath: path,
              addedAt: DateTime(2024),
            ),
        ],
    addPhotoToAlbum:
        (albumId, {required deviceSerial, required relPath}) async {
          final files = albumFiles.putIfAbsent(albumId, () => []);
          if (files.contains(relPath)) return false;
          files.add(relPath);
          return true;
        },
    downloadFileBytes: (path, {String? serial, String? fileName}) async =>
        bytes,
    thumbnailUrl: (path, {String? serial, String? size}) =>
        Uri.parse('https://quark.local$apiBasePath/thumbnails/$serial/$path'),
  );
}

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

  final png = testPng64;

  // #3361: re-adding a photo an album already holds said it was added, the
  // photos an album already held could be picked again, the sidebar's count
  // stayed stale after an add, and a one-photo album's tile went grey after
  // the viewer closed.
  group('album membership', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      ThumbnailCacheManager.instance = FakeThumbnailStore.of(png);
    });

    tearDown(() {
      imageCache
        ..clear()
        ..clearLiveImages();
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<PhotosController> pumpPage(
      WidgetTester tester,
      _FakeQuark quark, {
      String location = AppRoutes.photos,
    }) async {
      final controller = quark.controller(png);
      await pumpRouted(
        tester,
        size: const Size(1280, 800),
        brightness: Brightness.light,
        settle: false,
        initialLocation: location,
        routes: [
          GoRoute(
            path: AppRoutes.photos,
            builder: (context, state) => PhotosPage(
              album: state.uri.queryParameters[AppRoutes.photosAlbumParam],
              controller: controller,
            ),
          ),
        ],
      );
      await settle(tester);
      return controller;
    }

    Finder tile(String relPath) =>
        find.byKey(ValueKey('photo_tile_sd1:$relPath'));

    bool? selected(WidgetTester tester, String relPath) => tester
        .getSemantics(tile(relPath))
        .flagsCollection
        .isSelected
        .toBoolOrNull();

    Finder albumCount(String count) => find.descendant(
      of: find.byKey(const ValueKey('album_tile_1')),
      matching: find.text(count),
    );

    testWidgets('a photo already in the album says so, not "1 photo added"', (
      tester,
    ) async {
      final quark = _FakeQuark();
      await pumpPage(tester, quark);

      await tester.longPress(tile('camera/0.jpg'));
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('photo_selection_add_to_album')),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('album_picker_1')));
      await settle(tester);

      expect(find.text('Already in "Trips"'), findsOneWidget);
      expect(find.textContaining('added to'), findsNothing);
      expect(quark.albumFiles[1], ['camera/0.jpg']);
      expect(albumCount('1'), findsOneWidget);
    });

    testWidgets('adding photos to an album shows its own checked, and they '
        'cannot be picked', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpPage(tester, _FakeQuark(), location: '/photos?album=1');

      await tester.tap(find.byKey(const ValueKey('photos_add_to_album')));
      await settle(tester);

      expect(tile('camera/1.jpg'), findsOneWidget, reason: 'the library shows');
      expect(selected(tester, 'camera/0.jpg'), isTrue);
      expect(selected(tester, 'camera/1.jpg'), isFalse);

      await tester.tap(tile('camera/0.jpg'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(selected(tester, 'camera/0.jpg'), isTrue);
      expect(find.text('Done (0)'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a real add moves the sidebar count without a reload', (
      tester,
    ) async {
      final quark = _FakeQuark();
      final controller = await pumpPage(
        tester,
        quark,
        location: '/photos?album=1',
      );
      expect(albumCount('1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('photos_add_to_album')));
      await settle(tester);
      await tester.tap(tile('camera/1.jpg'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const ValueKey('photos_selection_done')));
      await settle(tester);

      expect(find.text('1 photo added to "Trips"'), findsOneWidget);
      expect(controller.selectedAlbumId, 1);
      expect(controller.photoCount, 2);
      expect(albumCount('2'), findsOneWidget);
    });

    testWidgets('a one-photo album repaints its tile after the viewer closes', (
      tester,
    ) async {
      await pumpPage(tester, _FakeQuark(), location: '/photos?album=1');

      ui.Image? shown() {
        final raw = find.descendant(
          of: tile('camera/0.jpg'),
          matching: find.byType(RawImage),
        );
        return raw.evaluate().isEmpty
            ? null
            : tester.widget<RawImage>(raw).image;
      }

      final before = shown();
      expect(before, isNotNull, reason: 'the tile paints no picture');

      await tester.tap(tile('camera/0.jpg'));
      await tester.pump(const Duration(milliseconds: 500));
      await settle(tester);
      expect(find.byType(ImageViewerPage), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byType(ImageViewerPage), findsNothing);

      final after = shown();
      expect(after, isNotNull, reason: 'the tile paints no picture');
      expect(after!.debugDisposed, isFalse);
      expect(after.isCloneOf(before!), isTrue, reason: 'decoded a second time');
      expect(tester.takeException(), isNull);
    });
  });

  // #3112: the Albums header folds the whole list away, and the page keeps
  // what was showing.
  group('albums section', () {
    setUp(mockPhotoManager);

    const desktop = Size(1280, 800);
    const frame = Duration(milliseconds: 16);
    const toggle = ValueKey('album_section_toggle');
    const allPhotos = ValueKey('album_sidebar_all_photos');
    final home = find.byKey(
      ValueKey('album_tile_${DemoPhotosService.homeAlbumId}'),
    );

    PhotosController sampleLibrary() => PhotosController(
      listCache: PhotosListCache(),
      albumsCache: AlbumsCache(),
      getPhotos: DemoPhotosService.getPhotos,
      activeHost: DemoPhotosService.activeHost,
      listFavoriteKeys: DemoPhotosService.listFavoriteKeys,
      toggleFavorite: DemoPhotosService.toggleFavorite,
      downloadFileBytes: DemoPhotosService.downloadFileBytes,
      thumbnailUrl: DemoPhotosService.thumbnailUrl,
      listAlbums: DemoPhotosService.listAlbums,
      listAlbumItems:
          (
            id, {
            sort = PhotoSortField.taken,
            order = PhotoSortOrder.desc,
            PhotoFilter filter = PhotoFilter.none,
          }) async =>
              DemoPhotosService.listAlbumItems(id, sort: sort, order: order),
    );

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(frame);
      }
    }

    Future<void> pumpSidebar(
      WidgetTester tester,
      PhotosController controller, {
      required Size size,
      TargetPlatform platform = TargetPlatform.iOS,
    }) async {
      await pumpRouted(
        tester,
        size: size,
        settle: false,
        initialLocation: AppRoutes.photos,
        theme: ThemeData(platform: platform),
        routes: [
          GoRoute(
            path: AppRoutes.photos,
            builder: (context, state) => PhotosPage(
              album: state.uri.queryParameters[AppRoutes.photosAlbumParam],
              controller: controller,
            ),
          ),
        ],
      );
      await settle(tester);
    }

    testWidgets('folding and reopening keeps the album, its branches, the '
        'sort and the grid, through a refresh', (tester) async {
      final controller = sampleLibrary();
      await pumpSidebar(tester, controller, size: desktop);
      await tester.scrollUntilVisible(
        home,
        100,
        scrollable: find
            .ancestor(
              of: find.byKey(
                ValueKey('album_tile_${DemoPhotosService.favoritesAlbumId}'),
              ),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(tester);
      await tester.tap(home);
      await settle(tester);
      controller.toggleAlbumExpanded(DemoPhotosService.homeAlbumId);
      await controller.setAlbumSort(AlbumSort.nameDesc);
      await settle(tester);
      final albums = controller.albums.map((a) => a.id).toList();
      final photos = controller.photos.map((p) => p.id).toList();
      expect(photos, isNotEmpty);

      await tester.tap(find.byKey(toggle));
      await settle(tester);
      await tester
          .state<PhotosPageState>(find.byType(PhotosPage))
          .manualRefresh();
      await settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.byType(AlbumTreeTile), findsNothing);
      expect(find.byKey(allPhotos), findsNothing);
      expect(find.byKey(const ValueKey('album_sort')), findsOneWidget);
      expect(find.byKey(const ValueKey('album_create')), findsOneWidget);
      expect(controller.selectedAlbumId, DemoPhotosService.homeAlbumId);
      expect(controller.photos.map((p) => p.id), photos);

      await tester.tap(find.byKey(toggle));
      await settle(tester);

      expect(home, findsOneWidget);
      expect(find.byKey(allPhotos), findsOneWidget);
      expect(controller.selectedAlbumId, DemoPhotosService.homeAlbumId);
      expect(controller.expandedAlbumIds, {DemoPhotosService.homeAlbumId});
      expect(controller.albumSort, AlbumSort.nameDesc);
      expect(controller.albums.map((a) => a.id), albums);
      expect(controller.photos.map((p) => p.id), photos);
    });
  });

  // #3497 on the Photos page: the look-back row sits above the library's
  // grid, opens its photos in the viewer, and drops a dismissed one.
  group('look back', () {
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
            png,
        thumbnailUrl: (path, {String? serial, String? size}) => sample,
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
        downloadFileBytes: (path, {serial}) async => png,
        thumbnailUrl: (path, {serial}) => sample,
      );

      await tester.runAsync(() async {
        await pumpApp(
          tester,
          PhotosPage(controller: controller, lookBack: lookBack),
          size: const Size(1280, 800),
          brightness: Brightness.light,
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
      final lookBack = LookBackController(
        getLookBack: () async =>
            const LookBackResponse(enabled: false, photos: []),
      );
      await tester.runAsync(() async {
        await pumpApp(
          tester,
          PhotosPage(controller: PhotosController.demo(), lookBack: lookBack),
          size: const Size(1280, 800),
          brightness: Brightness.light,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();

      expect(find.byType(LookBackStrip), findsNothing);
    });
  });

  group('recently deleted', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    tearDown(() => AppSettings.instance.demoMode.value = false);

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
      await pumpRouted(
        tester,
        size: size,
        brightness: Brightness.light,
        settle: false,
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
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('trash_changed event refreshes Recently deleted', (
      tester,
    ) async {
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
      await tester.tap(
        find.byKey(const ValueKey('library_photo_action_delete')),
      );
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

        controller.showSmartAlbum(null);
        await tester.pump();
        expect(find.byType(PhotosSearchBar), findsNothing);
      },
    );
  });

  // The household's shared library in Photos (#4181): its view beside All
  // photos, and moving photos into it.
  group('shared library', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    wire.PhotoItem photo(String name) => wire.PhotoItem(
      relPath: 'camera/$name',
      fileName: name,
      size: 1,
      mtime: 100,
      serial: '',
    );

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
      final c = controller(library);
      await pumpRouted(
        tester,
        size: size,
        brightness: Brightness.light,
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
      );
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
        expect(
          find.text('No photos in the shared library yet'),
          findsOneWidget,
        );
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
  });
}
