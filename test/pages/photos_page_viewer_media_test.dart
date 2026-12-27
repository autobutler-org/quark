import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/cast_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/pages/slideshow_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_widgets/quark_widgets.dart' show CastTarget, VideoBadge;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_thumbnail_store.dart';
import '../support/pump.dart';
import '../support/test_images.dart';

PhotosController _slideshowController(
  Uint8List bytes, {
  Set<String> favorites = const {},
  bool web = true,
}) => PhotosController(
  isWeb: web,
  searchDelay: Duration.zero,
  loadDeviceAssets: () async => const [],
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
      }) async {
        final names = [
          for (final name in ['0.jpg', '1.jpg', '2.jpg', '3.mp4'])
            if ((filter.q.isEmpty || name.contains(filter.q)) &&
                (!filter.favorites || favorites.contains('sd1:camera/$name')))
              name,
        ];
        return wire.PaginatedPhotosResponse(
          photos: [
            for (final name in names)
              wire.PhotoItem(
                relPath: 'camera/$name',
                fileName: name,
                size: 1,
                mtime: 0,
                serial: 'sd1',
              ),
          ],
          total: names.length,
          offset: 0,
          limit: limit,
        );
      },
  listFavoriteKeys: () async => favorites,
  listAlbums: ({bool tree = false}) async => [
    PhotoAlbum(
      id: 1,
      name: 'Trips',
      createdAt: DateTime(2024),
      updatedAt: DateTime(2024),
      itemCount: 3,
    ),
  ],
  listAlbumItems:
      (
        albumId, {
        PhotoSortField sort = PhotoSortField.added,
        PhotoSortOrder order = PhotoSortOrder.desc,
        PhotoFilter filter = PhotoFilter.none,
      }) async => [
        for (final (i, path) in [
          'camera/2.jpg',
          'camera/3.mp4',
          'camera/0.jpg',
        ].indexed)
          PhotoAlbumItem(
            id: i,
            albumId: albumId,
            deviceSerial: 'sd1',
            relPath: path,
            addedAt: DateTime(2024),
          ),
      ],
  downloadFileBytes: (path, {String? serial, String? fileName}) async => bytes,
  thumbnailUrl: (path, {String? serial, String? size}) =>
      Uri.parse('https://quark.local$apiBasePath/thumbnails/$serial/$path'),
);

void main() {
  final png = testPng64;

  // #4179: an album and a selection each play as a slideshow, in the grid's
  // order.
  group('slideshow', () {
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
      WidgetTester tester, {
      String location = AppRoutes.photos,
      Size size = const Size(1280, 800),
      Set<String> favorites = const {},
      bool web = true,
    }) async {
      final controller = _slideshowController(
        png,
        favorites: favorites,
        web: web,
      );
      await pumpRouted(
        tester,
        size: size,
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

    List<String> playing(WidgetTester tester) => [
      for (final photo
          in tester
              .widget<SlideshowPage>(find.byType(SlideshowPage))
              .controller
              .photos)
        photo.id,
    ];

    String? showing(WidgetTester tester) => tester
        .widget<SlideshowPage>(find.byType(SlideshowPage))
        .controller
        .current
        ?.id;

    Future<void> closeSlideshow(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byType(SlideshowPage), findsNothing);
    }

    testWidgets('Slideshow in an album plays its photos in the grid order', (
      tester,
    ) async {
      final controller = await pumpPage(tester, location: '/photos?album=1');
      final grid = [for (final photo in controller.photos) photo.id];
      expect(grid, hasLength(3));

      await tester.tap(find.byKey(const ValueKey('photos_slideshow')));
      await settle(tester);

      expect(find.byType(SlideshowPage), findsOneWidget);
      expect(playing(tester), [
        for (final id in grid)
          if (!id.endsWith('.mp4')) id,
      ]);

      await closeSlideshow(tester);
    });

    testWidgets('a phone plays an album from the Tools menu', (tester) async {
      final controller = await pumpPage(
        tester,
        location: '/photos?album=1',
        size: const Size(360, 640),
      );
      final grid = [for (final photo in controller.photos) photo.id];

      await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('photos_menu_slideshow')));
      await settle(tester);

      expect(playing(tester), [
        for (final id in grid)
          if (!id.endsWith('.mp4')) id,
      ]);
      expect(tester.takeException(), isNull);

      await closeSlideshow(tester);
    });

    testWidgets('Slideshow in the library plays the photos loaded so far', (
      tester,
    ) async {
      final controller = await pumpPage(tester);
      final grid = [for (final photo in controller.photos) photo.id];

      await tester.tap(find.byKey(const ValueKey('photos_slideshow')));
      await settle(tester);

      expect(playing(tester), [
        for (final id in grid)
          if (!id.endsWith('.mp4')) id,
      ]);

      await closeSlideshow(tester);
    });

    testWidgets('a phone plays the library from the Tools menu', (
      tester,
    ) async {
      await pumpPage(tester, size: const Size(360, 640));

      await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('photos_menu_slideshow')));
      await settle(tester);

      expect(find.byType(SlideshowPage), findsOneWidget);
      await closeSlideshow(tester);
    });

    testWidgets('Slideshow on search results plays only the matches', (
      tester,
    ) async {
      await pumpPage(tester);

      await tester.tap(find.byKey(const ValueKey('photos_search')));
      await settle(tester);
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('photos_search_field')),
          matching: find.byType(TextField),
        ),
        '0.jpg',
      );
      await tester.pump();
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('photos_slideshow')));
      await settle(tester);

      expect(playing(tester), ['sd1:camera/0.jpg']);
      await closeSlideshow(tester);
    });

    testWidgets('Slideshow on a category plays that category', (tester) async {
      final controller = await pumpPage(
        tester,
        web: false,
        favorites: {'sd1:camera/1.jpg'},
      );
      controller.selectCategory(PhotoCategory.favorites);
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('photos_slideshow')));
      await settle(tester);

      expect(playing(tester), ['sd1:camera/1.jpg']);
      await closeSlideshow(tester);
    });

    testWidgets('Slideshow in the viewer starts at the open photo', (
      tester,
    ) async {
      await pumpPage(tester);

      await tester.tap(tile('camera/2.jpg'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('image_viewer_more')));
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('image_viewer_more_slideshow')),
      );
      await settle(tester);

      expect(showing(tester), 'sd1:camera/2.jpg');
      expect(playing(tester), [
        'sd1:camera/0.jpg',
        'sd1:camera/1.jpg',
        'sd1:camera/2.jpg',
      ]);
      await closeSlideshow(tester);
    });

    testWidgets('Slideshow on a selection plays only the selection, in the '
        'grid order', (tester) async {
      final controller = await pumpPage(tester);
      final grid = [for (final photo in controller.photos) photo.id];

      await tester.longPress(tile('camera/2.jpg'));
      await settle(tester);
      await tester.tap(tile('camera/0.jpg'));
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.byKey(const ValueKey('photo_selection_slideshow')));
      await settle(tester);

      expect(find.byType(SlideshowPage), findsOneWidget);
      expect(playing(tester), [
        for (final id in grid)
          if (id == 'sd1:camera/0.jpg' || id == 'sd1:camera/2.jpg') id,
      ]);

      await closeSlideshow(tester);
    });

    group('Cast (#4191)', () {
      late List<String> cast;

      void withTV() {
        cast = [];
        final before = CastController.instance;
        CastController.instance = CastController(
          activeHost: () => 'quark',
          loadCurrent: () async => null,
          listTargets: () async => const [CastTarget(id: 'tv', name: 'TV')],
          startCast:
              ({
                required targetId,
                required photos,
                required startIndex,
                required intervalSeconds,
              }) async {
                cast = [for (final photo in photos) photo.relPath];
                throw const MessageException('the TV did not answer');
              },
        );
        addTearDown(() => CastController.instance = before);
      }

      Future<void> pickTV(WidgetTester tester) async {
        await tester.tap(find.byKey(const ValueKey('cast_target_tv')));
        await settle(tester);
      }

      testWidgets('shows only once a TV is found', (tester) async {
        await pumpPage(tester);
        expect(find.byKey(const ValueKey('photos_slideshow')), findsOneWidget);
        expect(find.byKey(const ValueKey('photos_cast')), findsNothing);
      });

      testWidgets('casts an album in the grid order, and says why when it '
          'cannot', (tester) async {
        withTV();
        final controller = await pumpPage(tester, location: '/photos?album=1');

        await tester.tap(find.byKey(const ValueKey('photos_cast')));
        await settle(tester);
        await pickTV(tester);

        expect(cast, [
          for (final photo in controller.photos)
            if (!photo.id.endsWith('.mp4')) photo.id.replaceFirst('sd1:', ''),
        ]);
        expect(find.text('The TV did not answer.'), findsOneWidget);
      });

      testWidgets('casts from the Tools menu on a phone', (tester) async {
        withTV();
        await pumpPage(tester, size: const Size(360, 640));

        await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('photos_menu_cast')));
        await settle(tester);
        await pickTV(tester);

        expect(cast, hasLength(3));
        expect(tester.takeException(), isNull);
      });

      testWidgets('casts only the selection', (tester) async {
        withTV();
        await pumpPage(tester);
        await tester.longPress(tile('camera/2.jpg'));
        await settle(tester);

        await tester.tap(find.byKey(const ValueKey('photo_selection_cast')));
        await settle(tester);
        await pickTV(tester);

        expect(cast, ['camera/2.jpg']);
      });
    });
  });

  // #3192: where photos dropped on the Photos page go.
  group('upload destination', () {
    StorageDevice device(String name, {String serial = ''}) => StorageDevice(
      name: name,
      devicePath: '/dev/$name',
      mountPoint: '/mnt/$name',
      fileSystem: 'ext4',
      totalBytes: 0,
      usedBytes: 0,
      availableBytes: 0,
      isInternal: serial.isEmpty,
      isEnabled: true,
      serial: serial,
    );

    Future<List<(String?, String)>> dropPhoto(
      WidgetTester tester,
      Future<List<StorageDevice>> Function() listDevices, {
      String? username,
    }) async {
      final uploads = <(String?, String)>[];
      final controller = PhotosController(
        isAdmin: () => username == null,
        currentUsername: () => username,
        loadDeviceAssets: () async => [],
        listDevices: listDevices,
        readDroppedFile: (file) async => Uint8List.fromList([1]),
        renderDroppedFile: (file) async => null,
        uploadFiles:
            (
              path,
              files, {
              String? serial,
              bool overwrite = false,
              bool keepBoth = false,
            }) async {
              uploads.add((serial, path));
              return const [];
            },
      );
      await pumpApp(
        tester,
        PhotosPage(controller: controller),
        brightness: Brightness.light,
      );

      final zone = tester.widget<UploadDropZone>(find.byType(UploadDropZone));
      zone.onDrop([
        DropItemFile.fromData(Uint8List.fromList([1]), path: 'a.jpg'),
      ]);
      await tester.pumpAndSettle();
      return uploads;
    }

    testWidgets('a failed device listing stops the upload and says so', (
      tester,
    ) async {
      const error = ApiException(500);
      final uploads = await dropPhoto(tester, () async => throw error);

      expect(uploads, isEmpty);
      expect(
        find.text(Errors.message(error, 'upload your photos')),
        findsOneWidget,
      );
    });

    testWidgets('several devices ask, starting where the sheet is told to', (
      tester,
    ) async {
      final uploads = await dropPhoto(
        tester,
        () async => [device('Built-in'), device('Stick', serial: 'USB1')],
      );
      expect(uploads, isEmpty);

      await tester.tap(find.byKey(const ValueKey('upload_target_1')));
      await tester.tap(find.byKey(const ValueKey('upload_target_confirm')));
      await tester.pumpAndSettle();

      expect(uploads, [('USB1', '')]);
    });

    // #5140: a home is on built-in storage alone, and only an admin may write
    // the top of a drive.
    testWidgets('an account that is not an admin drops into its home', (
      tester,
    ) async {
      final uploads = await dropPhoto(
        tester,
        () async => [device('Built-in'), device('Stick', serial: 'USB1')],
        username: 'ada',
      );

      expect(find.byKey(const ValueKey('upload_target_1')), findsNothing);
      expect(uploads, [(null, '/users/ada')]);
    });
  });

  // #3428: a video listed in Photos is a tile with a video badge, and tapping
  // it plays it from its streaming URL without downloading it as a photo.
  group('video', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('tapping a video plays it and downloads nothing', (
      tester,
    ) async {
      final downloads = <String>[];
      final played = <(Uri, String)>[];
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
            }) async => const wire.PaginatedPhotosResponse(
              photos: [
                wire.PhotoItem(
                  relPath: 'camera/clip.mp4',
                  fileName: 'clip.mp4',
                  size: 1,
                  mtime: 0,
                  serial: 'sd1',
                  isVideo: true,
                  duration: Duration(seconds: 42),
                ),
              ],
              total: 1,
              offset: 0,
              limit: 50,
            ),
        listFavoriteKeys: () async => {},
        listAlbums: ({bool tree = false}) async => [],
        downloadFileBytes: (path, {String? serial, String? fileName}) async {
          downloads.add(path);
          return null;
        },
        thumbnailUrl: (path, {String? serial, String? size}) => Uri(
          scheme: DemoPhotosService.assetScheme,
          path: '${DemoPhotosService.assetDir}/aurora.jpg',
        ),
        mediaUrl: (path, {String? serial}) =>
            Uri.parse('https://quark.local/media/$serial/$path'),
      );

      await tester.runAsync(() async {
        await pumpApp(
          tester,
          PhotosPage(
            controller: controller,
            playVideo: (context, url, name) async => played.add((url, name)),
          ),
          size: const Size(1280, 800),
          brightness: Brightness.light,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();

      final tile = find.byKey(const ValueKey('photo_tile_sd1:camera/clip.mp4'));
      expect(tile, findsOneWidget);
      expect(
        find.descendant(of: tile, matching: find.byType(VideoBadge)),
        findsOneWidget,
      );

      await tester.tap(tile);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();

      expect(played, [
        (
          Uri.parse('https://quark.local/media/sd1/camera/clip.mp4'),
          'clip.mp4',
        ),
      ]);
      expect(find.byType(ImageViewerPage), findsNothing);
      expect(downloads, isEmpty);
    });
  });

  // #3357: opened from a 364-photo library with one page of 50 loaded, the
  // viewer read "41 / 50" and stopped at photo 50.
  group('viewer total', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      // The page is pumped inside runAsync, so its refresh timer runs on the
      // real clock. A slow run outlasted the interval and listed twice (#5659).
      final interval = AppSettings.instance.refreshInterval.value;
      AppSettings.instance.refreshInterval.value = 0;
      addTearDown(() => AppSettings.instance.refreshInterval.value = interval);
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets(
      'the viewer counts the whole library and pages past the first 50',
      (tester) async {
        final pages = <int>[];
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
              }) async {
                pages.add(offset);
                final end = (offset + limit).clamp(0, 364);
                return wire.PaginatedPhotosResponse(
                  photos: [
                    for (var i = offset; i < end; i++)
                      wire.PhotoItem(
                        relPath: 'camera/$i.jpg',
                        fileName: '$i.jpg',
                        size: 1,
                        mtime: 0,
                        serial: 'sd1',
                      ),
                  ],
                  total: 364,
                  offset: offset,
                  limit: limit,
                );
              },
          listFavoriteKeys: () async => {},
          listAlbums: ({bool tree = false}) async => [],
          downloadFileBytes: (path, {String? serial, String? fileName}) async =>
              png,
          thumbnailUrl: (path, {String? serial, String? size}) => Uri(
            scheme: DemoPhotosService.assetScheme,
            path: '${DemoPhotosService.assetDir}/aurora.jpg',
          ),
        );

        await tester.runAsync(() async {
          await pumpApp(
            tester,
            PhotosPage(controller: controller),
            size: const Size(1280, 800),
            brightness: Brightness.light,
          );
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pump();
        expect(pages, [0]);
        expect(controller.photoCount, 364);

        await tester.tap(
          find.byKey(const ValueKey('photo_tile_sd1:camera/0.jpg')),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await settle(tester);
        expect(find.byType(ImageViewerPage), findsOneWidget);
        expect(find.text('1 / 364'), findsOneWidget);

        for (var i = 0; i < 50; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await settle(tester);
        }

        expect(find.text('51 / 364'), findsOneWidget);
        expect(pages, [0, 50]);
        expect(controller.photos.where((p) => p.isPlaceholder), hasLength(264));
      },
    );
  });
}
