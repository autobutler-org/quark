import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/widgets/photos/photos_bar_bottom.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/platform_channels.dart';
import '../support/pump.dart';
import '../support/unreachable_quark.dart';

/// Fails every request the way an unreachable Quark does, and remembers that
/// it was asked — the assertion demo mode needs is "nothing was asked".
class _RecordingHttpOverrides extends HttpOverrides {
  final List<Uri> requests = [];

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _RecordingHttpClient(requests);
}

class _RecordingHttpClient implements HttpClient {
  _RecordingHttpClient(this.requests);

  final List<Uri> requests;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    requests.add(url);
    return UnreachableQuarkHttpOverrides()
        .createHttpClient(null)
        .openUrl(method, url);
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) => openUrl(method, Uri(scheme: 'http', host: host, port: port, path: path));

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUp(mockPhotoManager);

  // #1746: with Demo mode on, the Photos page shows the bundled sample library
  // and talks to no Quark at all; with it off, nothing from the sample library
  // is rendered.
  group('demo mode', () {
    const desktopSize = Size(1400, 1400);
    final settings = AppSettings.instance;

    late HttpOverrides? priorOverrides;
    final recorder = _RecordingHttpOverrides();

    setUp(() async {
      priorOverrides = HttpOverrides.current;
      recorder.requests.clear();
      HttpOverrides.global = recorder;
      await settings.addHost(
        HostEntry(name: 'Demo', hostAddress: 'http://quark.test'),
      );
    });

    tearDown(() async {
      HttpOverrides.global = priorOverrides;
      await settings.setDemoMode(false);
      while (settings.hosts.isNotEmpty) {
        await settings.removeHost(settings.hosts.length - 1);
      }
    });

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<GoRouter> pumpPhotosRoute(
      WidgetTester tester, {
      Size size = desktopSize,
      String location = AppRoutes.photos,
    }) async {
      final router = await pumpRouted(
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
            ),
          ),
        ],
      );
      await settle(tester);
      return router;
    }

    Future<void> pumpPhotos(WidgetTester tester) async {
      await pumpApp(
        tester,
        const PhotosPage(),
        size: desktopSize,
        brightness: Brightness.light,
      );
      await settle(tester);
    }

    int gridPhotos(WidgetTester tester) =>
        tester.widget<PhotoGrid>(find.byType(PhotoGrid)).photos.length;

    Finder assetImages() => find.byWidgetPredicate(
      (w) => w is Image && w.image is AssetImage,
      description: 'an Image backed by a bundled asset',
    );

    testWidgets('shows the sample library without reaching the Quark', (
      tester,
    ) async {
      await settings.setDemoMode(true);

      await pumpPhotos(tester);

      expect(tester.takeException(), isNull);
      expect(
        gridPhotos(tester),
        DemoPhotosService.photos.length,
        reason: 'every sample photo gets a tile',
      );
      expect(find.text('Quark: ${DemoPhotosService.photos.length}'), findsOne);
      for (final album in DemoPhotosService.albums()) {
        expect(find.text(album.name), findsOneWidget, reason: album.name);
      }
      expect(find.text('No photos yet'), findsNothing);
      expect(
        recorder.requests,
        isEmpty,
        reason: 'demo mode must not touch the backend',
      );
    });

    // #2311: Photos selects through the same bar as Files and the trash.
    testWidgets('selecting wears the shared selection bar', (tester) async {
      await settings.setDemoMode(true);
      await pumpPhotos(tester);

      await tester.tap(find.byKey(const ValueKey('photos_select')));
      await tester.pump();

      expect(find.byType(FileSelectionBar), findsOneWidget);
      expect(find.text('0 selected'), findsOneWidget);
      expect(find.byKey(const ValueKey('file_selection_delete')), findsNothing);
      expect(find.text('Cancel'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('file_selection_toggle_all')));
      await tester.pump();
      expect(
        find.text('${DemoPhotosService.photos.length} selected'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('file_selection_cancel')));
      await tester.pump();
      expect(find.byType(FileSelectionBar), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // #1916: an album opens in place on the Photos page, and the URL follows.
    group('albums open in place', () {
      int count(int albumId) =>
          DemoPhotosService.listAlbumItems(albumId).length;

      testWidgets('tapping an album keeps the page and shows its photos', (
        tester,
      ) async {
        await settings.setDemoMode(true);
        final router = await pumpPhotosRoute(tester);
        final hiking = DemoPhotosService.hikingAlbumId;

        await tester.tap(find.byKey(ValueKey('album_tile_$hiking')));
        await settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.byType(PhotosPage), findsOneWidget);
        expect(router.state.uri.toString(), '/photos?album=Hiking');
        expect(assetImages(), findsNWidgets(count(hiking)));
        expect(
          find.byType(PhotoCategoryList),
          findsNothing,
          reason: 'the categories filter the library, so they hide in an album',
        );
        expect(
          find.byKey(const ValueKey('photos_add_to_album')),
          findsOneWidget,
        );
        expect(recorder.requests, isEmpty);

        await tester.tap(
          find.byKey(const ValueKey('album_sidebar_all_photos')),
        );
        await settle(tester);

        expect(router.state.uri.toString(), AppRoutes.photos);
        expect(gridPhotos(tester), DemoPhotosService.photos.length);
        expect(find.byType(PhotoCategoryList), findsOneWidget);
      });

      testWidgets('a system album offers no Add Photos', (tester) async {
        await settings.setDemoMode(true);
        await pumpPhotosRoute(
          tester,
          location: AppRoutes.photosAlbum('Favorites'),
        );

        expect(
          assetImages(),
          findsNWidgets(count(DemoPhotosService.favoritesAlbumId)),
        );
        expect(find.byKey(const ValueKey('photos_add_to_album')), findsNothing);
      });

      testWidgets('a link to an album lands on it', (tester) async {
        await settings.setDemoMode(true);
        final trip = DemoPhotosService.summerTripAlbumId;
        final router = await pumpPhotosRoute(
          tester,
          location: AppRoutes.photosAlbum('Summer Trip'),
        );

        expect(assetImages(), findsNWidgets(count(trip)));
        expect(router.state.uri.toString(), '/photos?album=Summer%20Trip');
      });

      testWidgets('a link by id or in another case is rewritten to the name', (
        tester,
      ) async {
        await settings.setDemoMode(true);
        final trip = DemoPhotosService.summerTripAlbumId;
        for (final location in [
          AppRoutes.photosAlbum('$trip'),
          AppRoutes.photosAlbum('summer trip'),
        ]) {
          final router = await pumpPhotosRoute(tester, location: location);

          expect(assetImages(), findsNWidgets(count(trip)), reason: location);
          expect(
            router.state.uri.queryParameters[AppRoutes.photosAlbumParam],
            'Summer Trip',
            reason: location,
          );
        }
      });

      testWidgets('a link to an unknown album shows All photos', (
        tester,
      ) async {
        await settings.setDemoMode(true);
        final router = await pumpPhotosRoute(
          tester,
          location: AppRoutes.photosAlbum('999'),
        );

        expect(gridPhotos(tester), DemoPhotosService.photos.length);
        expect(router.state.uri.toString(), AppRoutes.photos);
      });

      testWidgets('on a narrow screen, the Library picker opens an album', (
        tester,
      ) async {
        await settings.setDemoMode(true);
        await pumpPhotosRoute(tester, size: const Size(390, 400));
        expect(find.byType(AlbumSidebar), findsNothing);

        await tester.tap(find.byKey(const ValueKey('photos_library_picker')));
        await settle(tester);
        final home = DemoPhotosService.homeAlbumId;
        final homeRow = find.byKey(ValueKey('album_tile_$home'));
        await tester.ensureVisible(homeRow);
        await tester.pump();
        await tester.tap(homeRow);
        await settle(tester);

        expect(tester.takeException(), isNull);
        expect(find.byType(AlbumSidebar), findsNothing);
        expect(assetImages(), findsNWidgets(count(home)));
        expect(
          tester.getRect(assetImages().first).top,
          lessThan(400),
          reason: 'the album grid is in view',
        );
      });
    });

    testWidgets('an album link survives an unreachable Quark', (tester) async {
      final router = await pumpPhotosRoute(
        tester,
        location: AppRoutes.photosAlbum('Trips'),
      );

      expect(tester.takeException(), isNull);
      expect(
        router.state.uri.queryParameters[AppRoutes.photosAlbumParam],
        'Trips',
        reason: 'a failed album load must not erase the link',
      );
      expect(find.byType(QuarkDisconnectedView), findsOneWidget);
      expect(find.byType(QuarkLoader), findsNothing);
    });

    testWidgets('renders none of the sample library when off', (tester) async {
      await pumpPhotos(tester);

      expect(tester.takeException(), isNull);
      expect(assetImages(), findsNothing);
      for (final album in DemoPhotosService.albums()) {
        if (album.isSystemAlbum) continue;
        expect(find.text(album.name), findsNothing, reason: album.name);
      }
      expect(
        recorder.requests,
        isNotEmpty,
        reason: 'with demo mode off the page asks the Quark as before',
      );
    });
  });

  // #4149: on a phone the photo grid is the first thing under the app bar.
  group('phone layout', () {
    const frame = Duration(milliseconds: 16);

    PhotosController library({Completer<void>? albumsLoaded}) {
      final albums = [
        ...DemoPhotosService.albums(),
        for (var i = 0; i < 20 - DemoPhotosService.albums().length; i++)
          PhotoAlbum(
            id: 100 + i,
            name: 'Album $i',
            createdAt: DateTime.utc(2025),
            updatedAt: DateTime.utc(2025),
            itemCount: 0,
          ),
      ];
      return PhotosController(
        listCache: PhotosListCache(),
        albumsCache: AlbumsCache(),
        getPhotos: DemoPhotosService.getPhotos,
        activeHost: DemoPhotosService.activeHost,
        listFavoriteKeys: DemoPhotosService.listFavoriteKeys,
        toggleFavorite: DemoPhotosService.toggleFavorite,
        downloadFileBytes: DemoPhotosService.downloadFileBytes,
        thumbnailUrl: DemoPhotosService.thumbnailUrl,
        listAlbums: ({tree = true}) async {
          await albumsLoaded?.future;
          return albums;
        },
        listAlbumItems:
            (
              id, {
              sort = PhotoSortField.taken,
              order = PhotoSortOrder.desc,
              PhotoFilter filter = PhotoFilter.none,
            }) async =>
                DemoPhotosService.listAlbumItems(id, sort: sort, order: order),
      );
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(frame);
      }
    }

    Future<void> pumpPhotos(
      WidgetTester tester,
      PhotosController controller, {
      Size size = narrowViewport,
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
            builder: (context, state) => PhotosPage(
              album: state.uri.queryParameters[AppRoutes.photosAlbumParam],
              controller: controller,
            ),
          ),
        ],
      );
      await settle(tester);
    }

    ScrollPosition gridScroll(WidgetTester tester) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(QuarkSplitView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    double gapUnderBar(WidgetTester tester) {
      final barBottom = tester.getBottomLeft(find.byType(PhotosBarBottom)).dy;
      final firstTile = find
          .byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('photo_tile_') &&
                !(w.key! as ValueKey<String>).value.startsWith(
                  'photo_tile_m',
                ) &&
                !(w.key! as ValueKey<String>).value.startsWith('photo_tile_c'),
          )
          .first;
      return tester.getTopLeft(firstTile).dy - barBottom;
    }

    const maxHeaderHeight = 64.0;

    testWidgets('narrow: the grid starts under the app bar before and after '
        '20 albums load', (tester) async {
      final albumsLoaded = Completer<void>();
      final controller = library(albumsLoaded: albumsLoaded);
      await pumpPhotos(tester, controller);

      expect(find.byType(AlbumSidebar), findsNothing);
      expect(gridScroll(tester).pixels, 0);

      albumsLoaded.complete();
      await settle(tester);

      expect(controller.albums, hasLength(20));
      expect(tester.takeException(), isNull);
      expect(find.byType(AlbumSidebar), findsNothing);
      expect(gridScroll(tester).pixels, 0);
      expect(gapUnderBar(tester), inInclusiveRange(0, maxHeaderHeight));
    });

    testWidgets('narrow: the Library picker sheet shows an album', (
      tester,
    ) async {
      final controller = library();
      await pumpPhotos(tester, controller);
      final picker = find.byKey(const ValueKey('photos_library_picker'));
      expect(
        find.descendant(of: picker, matching: find.text('Library')),
        findsOneWidget,
      );

      await tester.tap(picker);
      await settle(tester);
      expect(find.byType(AlbumSidebar), findsOneWidget);
      expect(
        find.byKey(const ValueKey('album_sidebar_all_photos')),
        findsOneWidget,
      );

      final home = find.byKey(
        ValueKey('album_tile_${DemoPhotosService.homeAlbumId}'),
      );
      await tester.ensureVisible(home);
      await tester.pump();
      await tester.tap(home);
      await settle(tester);

      expect(controller.selectedAlbumId, DemoPhotosService.homeAlbumId);
      expect(find.byType(AlbumSidebar), findsNothing, reason: 'sheet closed');
      expect(
        find.descendant(of: picker, matching: find.text('Home')),
        findsOneWidget,
        reason: 'an album view shows the same chip, named for the album',
      );
      expect(gridScroll(tester).pixels, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('narrow: Grid size sits in the Tools menu', (tester) async {
      final controller = library();
      await pumpPhotos(tester, controller);
      expect(find.byKey(const ValueKey('photo_columns_slider')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('photos_menu_grid_size')));
      await settle(tester);

      final before = controller.columns;
      await tester.tap(find.byKey(const ValueKey('photo_columns_less')));
      await tester.pump();
      expect(controller.columns, before - 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('wide: the sidebar pane stays beside the grid', (tester) async {
      await pumpPhotos(tester, library(), size: wideViewport);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('split_view_sidebar')),
          matching: find.byType(AlbumSidebar),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('photo_columns_slider')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('photos_library_picker')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
