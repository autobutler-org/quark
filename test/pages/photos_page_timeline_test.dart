import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_timeline.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photos/photos_empty_state.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

int _secondsAt(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;

/// Builds a fake [PhotosController] backed by [total] photos whose timestamps
/// come from [mtimeOf], with optional [pageGates] to hold individual page
/// fetches open and optional [deviceAssets], [albums], and [albumItemsError].
PhotosController _makeController({
  required int total,
  required int Function(int i) mtimeOf,
  Map<int, Completer<void>>? pageGates,
  List<AssetEntity> deviceAssets = const [],
  List<PhotoAlbum> albums = const [],
  Object? albumItemsError,
}) {
  return PhotosController(
    isWeb: false,
    listCache: PhotosListCache(),
    albumsCache: AlbumsCache(),
    activeHost: () => 'quark.local',
    getPhotos:
        ({
          int offset = 0,
          int limit = 50,
          String? serial,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          final gate = pageGates?[offset ~/ PhotosController.pageSize];
          if (gate != null) await gate.future;
          final end = (offset + limit).clamp(0, total);
          return wire.PaginatedPhotosResponse(
            photos: [
              for (var i = offset; i < end; i++)
                wire.PhotoItem(
                  relPath: 'photos/p$i.jpg',
                  fileName: 'p$i.jpg',
                  size: 1,
                  mtime: mtimeOf(i),
                  serial: 'sd1',
                ),
            ],
            total: total,
            offset: offset,
            limit: limit,
          );
        },
    getPhotoTimeline:
        ({
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          final months = <({int year, int month, int count})>[];
          for (var i = 0; i < total; i++) {
            final date = DateTime.fromMillisecondsSinceEpoch(mtimeOf(i) * 1000);
            final last = months.lastOrNull;
            if (last != null &&
                last.year == date.year &&
                last.month == date.month) {
              months.last = (
                year: last.year,
                month: last.month,
                count: last.count + 1,
              );
            } else {
              months.add((year: date.year, month: date.month, count: 1));
            }
          }
          return PhotoTimelineResponse(months: months, total: total);
        },
    loadDeviceAssets: () async => deviceAssets,
    listFavoriteKeys: () async => <String>{},
    listAlbums: ({bool tree = true}) async => albums,
    listAlbumItems:
        (
          id, {
          sort = PhotoSortField.added,
          order = PhotoSortOrder.desc,
          filter = PhotoFilter.none,
        }) async {
          if (albumItemsError != null) throw albumItemsError;
          return const [];
        },
    listDevices: () async => [],
    thumbnailUrl: (path, {serial, size}) =>
        Uri.parse('http://quark.local$apiBasePath/thumbnails$path'),
  );
}

void main() {
  const photoManager = MethodChannel('com.fluttercandies/photo_manager');
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          photoManager,
          (_) async => throw MissingPluginException(),
        );
  });

  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(photoManager, null);
  });

  setUp(() {
    ThumbnailCacheManager.instance = FakeThumbnailStore(
      (_) => throw StateError('no thumbnails in this test'),
    );
    AppSettings.instance.photoSortField.value = PhotoSortField.added;
    AppSettings.instance.photoSortOrder.value = PhotoSortOrder.desc;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> pumpPage(
    WidgetTester tester,
    PhotosController controller, {
    Size size = wideViewport,
    String? initialAlbum,
  }) async {
    setViewport(tester, size);
    final router = GoRouter(
      initialLocation: AppRoutes.photosAlbum(initialAlbum),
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
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await settle(tester);
  }

  testWidgets('photos_zoom toggle shows on wide viewport and hides on phone', (
    tester,
  ) async {
    final wideController = _makeController(
      total: 20,
      mtimeOf: (i) => _secondsAt(DateTime(2025, 6 - i ~/ 10, 15)),
    );
    await pumpPage(tester, wideController, size: wideViewport);
    expect(find.byKey(const ValueKey('photos_zoom')), findsOneWidget);

    final narrowController = _makeController(
      total: 20,
      mtimeOf: (i) => _secondsAt(DateTime(2025, 6 - i ~/ 10, 15)),
    );
    await pumpPage(tester, narrowController, size: narrowViewport);
    expect(find.byKey(const ValueKey('photos_zoom')), findsNothing);
  });

  testWidgets('navigates Years -> Months -> Days via taps (#4564)', (
    tester,
  ) async {
    final controller = _makeController(
      total: 30,
      mtimeOf: (i) => _secondsAt(
        i < 10
            ? DateTime(2025, 6, 15)
            : i < 20
            ? DateTime(2024, 9, 10)
            : DateTime(2023, 3, 5),
      ),
    );
    await pumpPage(tester, controller);

    // Switch to Years via the segmented toggle.
    await tester.tap(find.text('Years'));
    await settle(tester);
    expect(find.byKey(const ValueKey('photo_years_view')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_year_2024')), findsOneWidget);

    // Tap 2024 -> Months view.
    await tester.tap(find.byKey(const ValueKey('photo_year_2024')));
    await settle(tester);
    expect(find.byKey(const ValueKey('photo_months_view')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_month_2024-09')), findsOneWidget);

    // Tap September 2024 -> Days grid.
    await tester.tap(find.byKey(const ValueKey('photo_month_2024-09')));
    await settle(tester);
    expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_tile_sd1:photos/p10.jpg')),
      findsOneWidget,
    );
  });

  testWidgets(
    'scrubber jump keeps target visible after sparse page expands day headers (#4564)',
    (tester) async {
      // 150 photos, each on a distinct day so loading a page turns 1 month
      // placeholder section into ~30 daily sections above the target.
      final page1Gate = Completer<void>();
      final page2Gate = Completer<void>();
      final base = DateTime(2025, 10, 20);
      final controller = _makeController(
        total: 150,
        mtimeOf: (i) => _secondsAt(base.subtract(Duration(days: i))),
        pageGates: {1: page1Gate, 2: page2Gate},
      );
      await pumpPage(tester, controller);

      // Jump via the Months view to the month containing index 100 (July 2025).
      await tester.tap(find.text('Months'));
      await settle(tester);
      final targetMonth = controller.timeline.firstWhere(
        (m) =>
            (m.startIndex ?? 0) <= 100 && (m.startIndex ?? 0) + m.count > 100,
      );
      final targetStart = targetMonth.startIndex!;
      // Ensure targetStart is in page 1 or page 2 (unloaded).
      expect(targetStart, greaterThanOrEqualTo(50));

      final monthsState = tester.state<PhotoMonthsViewState>(
        find.byType(PhotoMonthsView),
      );
      monthsState.jumpToMonth(
        year: targetMonth.year,
        month: targetMonth.month,
        startIndex: targetStart,
      );
      await settle(tester);

      await tester.tap(find.byKey(ValueKey('photo_month_${targetMonth.id}')));
      await settle(tester);

      // Now let page 1 and page 2 finish loading so placeholders before and at
      // targetStart expand into individual day sections.
      page1Gate.complete();
      page2Gate.complete();
      await settle(tester);

      final targetTile = find.byKey(
        ValueKey('photo_tile_sd1:photos/p$targetStart.jpg'),
      );
      expect(
        targetTile,
        findsOneWidget,
        reason: 'target photo should remain on screen after sparse pages load',
      );
      final topY = tester.getTopLeft(targetTile).dy;
      expect(topY, inInclusiveRange(0, 400));
    },
  );

  testWidgets(
    'selection mode in sparse library toggles Select all and forces Days (#4564)',
    (tester) async {
      final controller = _makeController(
        total: 300,
        mtimeOf: (i) => _secondsAt(DateTime(2025, 10 - i ~/ 30, 15)),
        pageGates: {for (var p = 1; p < 6; p++) p: Completer<void>()},
      );
      await pumpPage(tester, controller);
      expect(controller.photos, hasLength(300));
      expect(controller.selectablePhotoCount, 50);

      // Zoom out to Years first.
      await tester.tap(find.text('Years'));
      await settle(tester);
      expect(find.byKey(const ValueKey('photo_years_view')), findsOneWidget);

      // Tapping Select resets zoom to Days and shows FileSelectionBar.
      await tester.tap(find.byKey(const ValueKey('photos_select')));
      await settle(tester);
      expect(find.byType(FileSelectionBar), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
      expect(find.byKey(const ValueKey('photos_zoom')), findsNothing);

      // Select all selects the 50 loaded tiles and flips to Deselect all.
      await tester.tap(find.byKey(const ValueKey('file_selection_toggle_all')));
      await settle(tester);
      expect(controller.selectedIds.length, controller.selectablePhotoCount);
      expect(find.text('Deselect all'), findsOneWidget);

      // Tapping Deselect all clears the selection.
      await tester.tap(find.byKey(const ValueKey('file_selection_toggle_all')));
      await settle(tester);
      expect(controller.selectedIds, isEmpty);
      expect(find.text('Select all'), findsOneWidget);

      // Pinching out while in selection mode does not leave Days.
      final center = tester.getCenter(
        find.byKey(const ValueKey('photo_zoom_view')),
      );
      final g1 = await tester.startGesture(center - const Offset(100, 0));
      final g2 = await tester.startGesture(center + const Offset(100, 0));
      await g1.moveTo(center - const Offset(10, 0));
      await g2.moveTo(center + const Offset(10, 0));
      await g1.up();
      await g2.up();
      await settle(tester);
      expect(controller.zoomLevel, PhotoZoomLevel.days);
      expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
    },
  );

  testWidgets(
    'PhotoYearsView and PhotoMonthsView display album load errors (#4564)',
    (tester) async {
      final controller = _makeController(
        total: 10,
        mtimeOf: (i) => _secondsAt(DateTime(2025, 6, 15)),
        albums: [
          PhotoAlbum(
            id: 1,
            name: 'Trips',
            createdAt: DateTime(2024),
            updatedAt: DateTime(2024),
            itemCount: 3,
          ),
        ],
        albumItemsError: const ApiException(500),
      );
      await pumpPage(tester, controller, initialAlbum: 'Trips');

      final expectedError = Errors.message(
        const ApiException(500),
        'load the album',
      );
      expect(find.text(expectedError), findsOneWidget);

      // Switch to Years: error must still display, not empty state.
      await tester.tap(find.text('Years'));
      await settle(tester);
      expect(find.text(expectedError), findsOneWidget);
      expect(find.byType(PhotosEmptyState), findsNothing);

      // Switch to Months: error must still display, not empty state.
      await tester.tap(find.text('Months'));
      await settle(tester);
      expect(find.text(expectedError), findsOneWidget);
      expect(find.byType(PhotosEmptyState), findsNothing);
    },
  );

  testWidgets(
    'All category with repeated month/year has unique keys and jumps to tapped section (#4564)',
    (tester) async {
      final controller = _makeController(
        total: 20,
        mtimeOf: (i) =>
            _secondsAt(i < 10 ? DateTime(2025, 3, 15) : DateTime(2024, 12, 15)),
        deviceAssets: [
          AssetEntity(
            id: 'mob_mar_0',
            typeInt: 1,
            width: 1,
            height: 1,
            createDateSecond: _secondsAt(DateTime(2025, 3, 10)),
          ),
          AssetEntity(
            id: 'mob_mar_1',
            typeInt: 1,
            width: 1,
            height: 1,
            createDateSecond: _secondsAt(DateTime(2025, 3, 5)),
          ),
        ],
      );
      await pumpPage(tester, controller);
      controller.selectCategory(PhotoCategory.all);
      await settle(tester);
      expect(tester.takeException(), isNull);

      // Years view shows both 2025 tiles with distinct keys.
      await tester.tap(find.text('Years'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('photo_year_2025')), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_year_2025_1')), findsOneWidget);

      // Tapping the second 2025 (Mobile) opens Months with distinct keys.
      await tester.tap(find.byKey(const ValueKey('photo_year_2025_1')));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('photo_month_2025-03_1')),
        findsOneWidget,
      );

      // Tapping the second 2025-03 (Mobile) jumps to Mobile's section (index 20).
      await tester.tap(find.byKey(const ValueKey('photo_month_2025-03_1')));
      await settle(tester);
      expect(tester.takeException(), isNull);
      final scrubber = tester.widget<PhotoTimelineScrubber>(
        find.byType(PhotoTimelineScrubber),
      );
      expect(scrubber.value, 20);
    },
  );

  testWidgets(
    'resets scrubber top photo across category/sort changes and disables timeline on undated-only view (#4564)',
    (tester) async {
      final controller = _makeController(
        total: 60,
        mtimeOf: (i) => _secondsAt(DateTime(2025, 10 - i ~/ 10, 15)),
        deviceAssets: [
          AssetEntity(id: 'undated_dev', typeInt: 1, width: 1, height: 1),
        ],
      );
      await pumpPage(tester, controller);

      // Jump to a later month so _topPhoto is non-zero.
      await tester.tap(find.text('Months'));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('photo_month_2025-08')));
      await settle(tester);
      expect(
        tester
            .widget<PhotoTimelineScrubber>(find.byType(PhotoTimelineScrubber))
            .value,
        greaterThan(0),
      );

      // Changing sort resets _topPhoto to 0.
      await controller.setSort(PhotoSortField.added, PhotoSortOrder.asc);
      await settle(tester);
      expect(
        tester
            .widget<PhotoTimelineScrubber>(find.byType(PhotoTimelineScrubber))
            .value,
        0,
      );

      // Switching to undated-only Mobile category disables timeline and stays on Days.
      controller.selectCategory(PhotoCategory.mobile);
      await settle(tester);
      expect(find.byKey(const ValueKey('photos_zoom')), findsNothing);
      expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('photo_tile_asset:undated_dev')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'manual scroll clears sparse jump anchor so later page loads do not yank scroll (#4564)',
    (tester) async {
      final page1Gate = Completer<void>();
      final page2Gate = Completer<void>();
      final base = DateTime(2025, 10, 20);
      final controller = _makeController(
        total: 150,
        mtimeOf: (i) => _secondsAt(base.subtract(Duration(days: i))),
        pageGates: {1: page1Gate, 2: page2Gate},
      );
      await pumpPage(tester, controller);

      // Scrub via the scrubber keyboard End key to the last month (in page 2).
      final scrubber = find.byKey(const ValueKey('photo_timeline_scrubber'));
      await tester.tap(scrubber);
      await tester.pump();
      // Jump directly via Months view to month containing index 100.
      await tester.tap(find.text('Months'));
      await settle(tester);
      final targetMonth = controller.timeline.firstWhere(
        (m) =>
            (m.startIndex ?? 0) <= 100 && (m.startIndex ?? 0) + m.count > 100,
      );
      final targetStart = targetMonth.startIndex!;
      tester
          .state<PhotoMonthsViewState>(find.byType(PhotoMonthsView))
          .jumpToMonth(
            year: targetMonth.year,
            month: targetMonth.month,
            startIndex: targetStart,
          );
      await settle(tester);
      await tester.tap(find.byKey(ValueKey('photo_month_${targetMonth.id}')));
      await settle(tester);

      // Manually scroll back toward the top, which must clear the anchor.
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(PhotoZoomView),
          matching: find.byType(Scrollable),
        ),
      );
      scrollable.position.jumpTo(0);
      await settle(tester);
      expect(scrollable.position.pixels, 0);

      // Now complete page 1 and page 2: the view must stay at top (0), not
      // yank back to targetStart.
      page1Gate.complete();
      page2Gate.complete();
      await settle(tester);
      expect(scrollable.position.pixels, 0);
    },
  );

  testWidgets(
    'Add photos from an album in Months view resets zoom to Days (#4564)',
    (tester) async {
      final controller = _makeController(
        total: 30,
        mtimeOf: (i) => _secondsAt(DateTime(2025, 6 - i ~/ 10, 15)),
        albums: [
          PhotoAlbum(
            id: 1,
            name: 'Trips',
            createdAt: DateTime(2024),
            updatedAt: DateTime(2024),
            itemCount: 0,
          ),
        ],
      );
      await pumpPage(tester, controller, initialAlbum: 'Trips');

      // Switch to Months on the album, then tap Add photos in the empty state.
      await tester.tap(find.text('Months'));
      await settle(tester);
      expect(controller.zoomLevel, PhotoZoomLevel.months);

      await tester.tap(find.text('Add photos'));
      await settle(tester);
      expect(controller.selectionMode, isTrue);
      expect(controller.zoomLevel, PhotoZoomLevel.days);
      expect(find.byType(FileSelectionBar), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
    },
  );

  testWidgets('rapid zoom toggles keep the final zoom level cleanly (#4564)', (
    tester,
  ) async {
    final controller = _makeController(
      total: 30,
      mtimeOf: (i) => _secondsAt(DateTime(2025, 6 - i ~/ 10, 15)),
    );
    await pumpPage(tester, controller);

    await tester.tap(find.text('Months'));
    await tester.pump();
    await tester.tap(find.text('Years'));
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(controller.zoomLevel, PhotoZoomLevel.years);
    expect(find.byKey(const ValueKey('photo_years_view')), findsOneWidget);
  });
}
