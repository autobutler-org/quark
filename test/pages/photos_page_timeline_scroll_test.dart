import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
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
import 'package:quark/utils/thumbnail_version.dart';
import 'package:quark/widgets/photos/photos_empty_state.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_thumbnail_store.dart';
import '../support/photos_scale_scroll_harness.dart';
import '../support/platform_channels.dart';
import '../support/pump.dart';

/// How many photos the synthetic library holds. CI runs 500: five times what
/// the image cache keeps, and more pages than the first screen may load. The
/// time goes to building tiles, so it grows with this (#5785). The nightly
/// Chrome and iOS runs scroll 10,000, and so does
/// `flutter test --dart-define=PHOTOS_SCALE_COUNT=10000 <this file>`.
const _count = int.fromEnvironment('PHOTOS_SCALE_COUNT', defaultValue: 500);

const _scrollMonthCount = 120;

int _scrollMonthMtime(int i) =>
    DateTime.utc(2025, 6, 28).millisecondsSinceEpoch ~/ 1000 - i * 10 * 86400;

const _recycleCount = 300;

String _recycleName(int i) => 'p$i.png';

String _recycleNameOf(String url) => Uri.parse(url).pathSegments.last;

Color _recycleColor(int i) => Color.fromARGB(
  255,
  (i * 67) % 256,
  (i * 131 + 40) % 256,
  (i * 29 + 90) % 256,
);

FakeThumbnailStore _recycleStore(
  Map<String, Uint8List> images, {
  Set<String>? failNext,
}) => FakeThumbnailStore((url) {
  final name = _recycleNameOf(url);
  if (failNext?.remove(name) ?? false) {
    throw HttpExceptionWithStatus(
      503,
      'Service Unavailable',
      uri: Uri.parse(url),
    );
  }
  return images[name]!;
});

Future<Uint8List> _recyclePng(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(8, 8);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

Future<Color> _recycleCenterColor(ui.Image image) async {
  final bytes = (await image.toByteData())!;
  final offset = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
  return Color.fromARGB(
    bytes.getUint8(offset + 3),
    bytes.getUint8(offset),
    bytes.getUint8(offset + 1),
    bytes.getUint8(offset + 2),
  );
}

int _secondsAt(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;

PhotosController _timelineController({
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
          PhotoFilter filter = PhotoFilter.none,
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
  TestWidgetsFlutterBinding.ensureInitialized();

  // #3365: the Photos grid, left open and idle, asked for the first page of
  // photos, the favorites and the album tree again every few seconds while
  // the Quark was still reading capture dates, and forever when that count
  // stopped going down.
  group('idle fetch', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppSettings.instance.photoSortField.value = PhotoSortField.taken;
      mockPhotoManager();
    });

    tearDown(() {
      AppSettings.instance.photoSortField.value = PhotoSortField.added;
    });

    Future<({int photos, int favorites, int albums})> idle(
      WidgetTester tester,
      List<int> pending,
    ) async {
      var photos = 0, favorites = 0, albums = 0;
      final controller = PhotosController(
        getPhotos:
            ({
              int offset = 0,
              int limit = 0,
              String? serial,
              sort = PhotoSortField.added,
              order = PhotoSortOrder.desc,
              PhotoFilter filter = PhotoFilter.none,
            }) async {
              final left = pending[photos.clamp(0, pending.length - 1)];
              photos++;
              return wire.PaginatedPhotosResponse(
                photos: const [],
                total: 0,
                offset: 0,
                limit: limit,
                pendingDates: left,
              );
            },
        activeHost: () => 'quark.local',
        listFavoriteKeys: () async {
          favorites++;
          return <String>{};
        },
        listAlbums: ({bool tree = true}) async {
          albums++;
          return [];
        },
        listDevices: () async => [],
        loadDeviceAssets: () async => [],
      );
      await pumpApp(
        tester,
        PhotosPage(controller: controller),
        brightness: Brightness.light,
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      final counts = (photos: photos, favorites: favorites, albums: albums);
      await tester.pumpWidget(const SizedBox());
      return counts;
    }

    testWidgets('an idle library is fetched once', (tester) async {
      final counts = await idle(tester, [0]);

      expect(counts, (photos: 1, favorites: 1, albums: 1));
    });

    testWidgets('while capture dates land, only the photos are asked again', (
      tester,
    ) async {
      final counts = await idle(tester, [3, 2, 1, 0]);

      expect(counts, (photos: 4, favorites: 1, albums: 1));
    });

    testWidgets('a capture-date count that stops dropping stops the asking', (
      tester,
    ) async {
      final counts = await idle(tester, [5]);

      expect(counts, (photos: 2, favorites: 1, albums: 1));
    });
  });

  // #3484: a library many screens deep, flung to the bottom and back
  // three times while the image cache is held too small to keep what leaves
  // the screen, shows every tile its own picture.
  group('scale scroll', () {
    final harness = PhotosScaleScrollHarness(count: _count);

    setUp(() => SharedPreferences.setMockInitialValues({}));
    setUpAll(PhotosScaleScrollHarness.installChannelMocks);
    tearDownAll(PhotosScaleScrollHarness.uninstallChannelMocks);

    testWidgets('encodeSolidPng produces decodable PNGs for every tile size', (
      tester,
    ) async {
      for (final (i, side) in const [8, 24, 64, 512].indexed) {
        final color = PhotosScaleScrollHarness.colorOf(i);
        final bytes = PhotosScaleScrollHarness.encodeSolidPng(color, side);
        final decoded = await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(bytes);
          final frame = await codec.getNextFrame();
          final rgba = await frame.image.toByteData();
          final result = (
            width: frame.image.width,
            height: frame.image.height,
            pixel: Color.fromARGB(
              rgba!.getUint8(3),
              rgba.getUint8(0),
              rgba.getUint8(1),
              rgba.getUint8(2),
            ),
          );
          frame.image.dispose();
          codec.dispose();
          return result;
        });
        expect(decoded!.width, side);
        expect(decoded.height, side);
        expect(decoded.pixel, color);
      }
    });

    // The Chrome run failed every night because the version PhotosController
    // puts on a thumbnail URL landed inside the picture's own data (#5211).
    testWidgets('a data URI still decodes once a version is added to it', (
      tester,
    ) async {
      for (final i in const [0, 1, 2, 3]) {
        final url = withThumbnailVersion(
          harness.dataUriFor('p$i.png'),
          '1700000000.0',
        );
        final samples = await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(
            url.data!.contentAsBytes(),
          );
          final image = (await codec.getNextFrame()).image;
          final colors = await PhotosScaleScrollHarness.samplesOf(image);
          image.dispose();
          codec.dispose();
          return colors;
        });
        expect(samples, everyElement(harness.library[i].color));
      }
    });

    // The iOS Simulator resizes with a filter that blends the outermost pixels
    // into transparency; a corner that is really black still has to fail (#5211).
    testWidgets('samples skip the edge pixels but not a black corner', (
      tester,
    ) async {
      const own = Color(0xFF404040);
      Future<List<Color>> samples({required bool blackCorner}) async =>
          (await tester.runAsync(() async {
            final recorder = ui.PictureRecorder();
            final canvas = Canvas(recorder)
              ..drawRect(
                const Rect.fromLTWH(1, 1, 398, 398),
                Paint()..color = own,
              );
            if (blackCorner) {
              canvas.drawRect(
                const Rect.fromLTWH(0, 0, 100, 100),
                Paint()..color = const Color(0xFF000000),
              );
            }
            final picture = recorder.endRecording();
            final image = await picture.toImage(400, 400);
            final colors = await PhotosScaleScrollHarness.samplesOf(image);
            image.dispose();
            picture.dispose();
            return colors!;
          }))!;

      expect(await samples(blackCorner: false), everyElement(own));
      expect(
        await samples(blackCorner: true),
        contains(const Color(0xFF000000)),
      );
    });

    for (final (label, size) in [
      ('phone', const Size(390, 844)),
      ('desktop', const Size(1440, 900)),
    ]) {
      testWidgets('$label: $_count photos flung to the bottom and back '
          '${PhotosScaleScrollHarness.defaultRounds} times show every tile its '
          'own picture', (tester) async {
        await harness.run(tester, label: label, viewportSize: size);
        // No check reads the semantics tree, and keeping it up to date is a
        // seventh of the run.
      }, semanticsEnabled: false);
    }
  });

  // #4155: scrolling the Photos grid puts nothing over the photos. The pinned
  // month header is the only month the grid names while it scrolls; no label
  // floats at the edge of the grid.
  group('scroll month', () {
    setUp(() {
      mockPhotoManager();
    });

    PhotosController library() => PhotosController(
      getPhotos:
          ({
            int offset = 0,
            int limit = 0,
            String? serial,
            sort = PhotoSortField.added,
            order = PhotoSortOrder.desc,
            PhotoFilter filter = PhotoFilter.none,
          }) async {
            final end = limit == 0
                ? _scrollMonthCount
                : (offset + limit).clamp(0, _scrollMonthCount);
            return wire.PaginatedPhotosResponse(
              photos: [
                for (var i = offset; i < end; i++)
                  wire.PhotoItem(
                    relPath: '/photos/p$i.jpg',
                    fileName: 'p$i.jpg',
                    size: 1,
                    mtime: _scrollMonthMtime(i),
                    serial: '',
                  ),
              ],
              total: _scrollMonthCount,
              offset: offset,
              limit: limit,
            );
          },
      activeHost: () => 'quark.local',
      listFavoriteKeys: () async => <String>{},
      loadDeviceAssets: () async => [],
      listAlbums: ({bool tree = true}) async => [],
      listDevices: () async => [],
      thumbnailUrl: (path, {serial, size}) =>
          Uri.parse('http://quark.local$apiBasePath/thumbnails$path'),
    );

    Finder monthTexts() => find.byWidgetPredicate(
      (w) =>
          w is Text &&
          RegExp(
            r'^([A-Z][a-z]+, )?[A-Z][a-z]+ (\d{1,2}, )?\d{4}$',
          ).hasMatch(w.data ?? ''),
    );

    for (final (label, size) in [
      ('phone', const Size(390, 844)),
      ('desktop', const Size(1440, 900)),
    ]) {
      testWidgets('$label: a scroll shows no month label over the photos', (
        tester,
      ) async {
        ThumbnailCacheManager.instance = FakeThumbnailStore(
          (_) => throw StateError('no thumbnails in this test'),
        );
        await pumpApp(
          tester,
          PhotosPage(controller: library()),
          size: size,
          brightness: Brightness.light,
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byType(PhotoGridTile), findsWidgets);

        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PhotoGridTile).first),
        );
        for (var i = 0; i < 8; i++) {
          await gesture.moveBy(const Offset(0, -120));
          await tester.pump(const Duration(milliseconds: 16));
        }

        final shown = monthTexts();
        expect(shown, findsWidgets, reason: 'the pinned header names a date');
        for (final element in shown.evaluate()) {
          expect(
            find.ancestor(
              of: find.byWidget(element.widget),
              matching: find.byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith(
                      'photo_grid_section_',
                    ),
              ),
            ),
            findsOneWidget,
            reason:
                '"${(element.widget as Text).data}" is shown outside a '
                'month header',
          );
        }

        await gesture.up();
        await tester.pump(const Duration(seconds: 2));
      });
    }
  });

  // #3349: after scrolling the Photos grid away and back, every tile that had
  // shown its thumbnail shows it again, its own one, rather than painting
  // black.
  group('scroll recycle', () {
    final images = <String, Uint8List>{};

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      mockPhotoManager();
    });

    PhotosController library() => PhotosController(
      getPhotos:
          ({
            int offset = 0,
            int limit = 0,
            String? serial,
            sort = PhotoSortField.added,
            order = PhotoSortOrder.desc,
            PhotoFilter filter = PhotoFilter.none,
          }) async {
            final end = limit == 0
                ? _recycleCount
                : (offset + limit).clamp(0, _recycleCount);
            return wire.PaginatedPhotosResponse(
              photos: [
                for (var i = offset; i < end; i++)
                  wire.PhotoItem(
                    relPath: '/photos/${_recycleName(i)}',
                    fileName: _recycleName(i),
                    size: 1,
                    mtime: _recycleCount - i,
                    serial: '',
                  ),
              ],
              total: _recycleCount,
              offset: offset,
              limit: limit,
            );
          },
      activeHost: () => 'quark.local',
      listFavoriteKeys: () async => <String>{},
      loadDeviceAssets: () async => [],
      listAlbums: ({bool tree = true}) async => [],
      listDevices: () async => [],
      thumbnailUrl: (path, {serial, size}) =>
          Uri.parse('http://quark.local$apiBasePath/thumbnails$path'),
    );

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Finder tileOf(String name) => find.byWidgetPredicate(
      (w) => w is PhotoGridTile && w.item.name == name,
    );

    List<String> onScreen(WidgetTester tester) {
      final screen = Offset.zero & tester.view.physicalSize;
      return [
        for (final element in find.byType(PhotoGridTile).evaluate())
          if (screen.contains(
                tester.getTopLeft(find.byWidget(element.widget)),
              ) &&
              screen.contains(
                tester.getBottomRight(find.byWidget(element.widget)) -
                    const Offset(1, 1),
              ))
            (element.widget as PhotoGridTile).item.name,
      ];
    }

    Future<void> expectShowsOwnThumbnail(
      WidgetTester tester,
      String name,
    ) async {
      final raw = find.descendant(
        of: tileOf(name),
        matching: find.byType(RawImage),
      );
      expect(raw, findsOneWidget, reason: '$name has no image widget');
      final image = tester.widget<RawImage>(raw).image;
      expect(image, isNotNull, reason: '$name paints no picture');
      expect(image!.debugDisposed, isFalse, reason: "$name's picture is gone");
      final color = await tester.runAsync(() => _recycleCenterColor(image));
      final i = int.parse(name.substring(1, name.indexOf('.')));
      expect(
        color,
        _recycleColor(i),
        reason: "$name shows another photo's picture",
      );
    }

    Future<ScrollPosition> pumpPage(
      WidgetTester tester,
      FakeThumbnailStore store,
      Size size,
    ) async {
      if (images.isEmpty) {
        await tester.runAsync(() async {
          for (var i = 0; i < _recycleCount; i++) {
            images[_recycleName(i)] = await _recyclePng(_recycleColor(i));
          }
        });
      }
      ThumbnailCacheManager.instance = store;
      final cacheSize = imageCache.maximumSize;
      imageCache
        ..clear()
        ..clearLiveImages()
        ..maximumSize = 20;
      addTearDown(() {
        imageCache
          ..clear()
          ..clearLiveImages()
          ..maximumSize = cacheSize;
      });
      await pumpApp(
        tester,
        PhotosPage(controller: library()),
        size: size,
        brightness: Brightness.light,
      );
      await settle(tester);
      return tester
          .state<ScrollableState>(
            find
                .ancestor(
                  of: find.byType(PhotoGridTile).first,
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
    }

    for (final (label, size) in [
      ('phone', const Size(390, 844)),
      ('desktop', const Size(1440, 900)),
    ]) {
      testWidgets('$label: tiles reload their thumbnails after scrolling away '
          'and back', (tester) async {
        final store = _recycleStore(images);
        final position = await pumpPage(tester, store, size);

        final first = onScreen(tester);
        expect(first.length, greaterThan(4));
        for (final name in first) {
          await expectShowsOwnThumbnail(tester, name);
        }

        for (var i = 1; i <= 4; i++) {
          position.jumpTo((size.height * i).clamp(0, position.maxScrollExtent));
          await settle(tester);
        }
        expect(position.pixels, greaterThan(size.height * 2));
        for (final name in first) {
          expect(
            tileOf(name),
            findsNothing,
            reason: '$name was never disposed',
          );
        }

        position.jumpTo(0);
        await settle(tester);

        for (final name in first) {
          expect(
            store.fetched.map(_recycleNameOf).where((n) => n == name).length,
            2,
          );
          await expectShowsOwnThumbnail(tester, name);
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('$label: a tile whose reload answers 503 retries and ends on '
          'its thumbnail', (tester) async {
        final failNext = <String>{};
        final store = _recycleStore(images, failNext: failNext);
        final position = await pumpPage(tester, store, size);
        final first = onScreen(tester);
        final victim = first.first;

        for (var i = 1; i <= 4; i++) {
          position.jumpTo((size.height * i).clamp(0, position.maxScrollExtent));
          await settle(tester);
        }
        expect(tileOf(victim), findsNothing);

        failNext.add(victim);
        position.jumpTo(0);
        await settle(tester);
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(seconds: 1));
          await settle(tester);
        }

        expect(
          store.fetched.map(_recycleNameOf).where((n) => n == victim).length,
          3,
        );
        await expectShowsOwnThumbnail(tester, victim);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('timeline', () {
    setUp(() {
      ThumbnailCacheManager.instance = FakeThumbnailStore(
        (_) => throw StateError('no thumbnails in this test'),
      );
      AppSettings.instance.photoSortField.value = PhotoSortField.added;
      AppSettings.instance.photoSortOrder.value = PhotoSortOrder.desc;
      mockPhotoManager();
    });

    tearDown(() {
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
      await pumpRouted(
        tester,
        size: size,
        brightness: Brightness.light,
        settle: false,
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
      await settle(tester);
    }

    testWidgets(
      'photos_zoom toggle shows on wide viewport and hides on phone',
      (tester) async {
        final wideController = _timelineController(
          total: 20,
          mtimeOf: (i) => _secondsAt(DateTime(2025, 6 - i ~/ 10, 15)),
        );
        await pumpPage(tester, wideController, size: wideViewport);
        expect(find.byKey(const ValueKey('photos_zoom')), findsOneWidget);

        final narrowController = _timelineController(
          total: 20,
          mtimeOf: (i) => _secondsAt(DateTime(2025, 6 - i ~/ 10, 15)),
        );
        await pumpPage(tester, narrowController, size: narrowViewport);
        expect(find.byKey(const ValueKey('photos_zoom')), findsNothing);
      },
    );

    testWidgets('navigates Years -> Months -> Days via taps (#4564)', (
      tester,
    ) async {
      final controller = _timelineController(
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

      await tester.tap(find.text('Years'));
      await settle(tester);
      expect(find.byKey(const ValueKey('photo_years_view')), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_year_2024')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('photo_year_2024')));
      await settle(tester);
      expect(find.byKey(const ValueKey('photo_months_view')), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_month_2024-09')), findsOneWidget);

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
        final page1Gate = Completer<void>();
        final page2Gate = Completer<void>();
        final base = DateTime(2025, 10, 20);
        final controller = _timelineController(
          total: 150,
          mtimeOf: (i) => _secondsAt(base.subtract(Duration(days: i))),
          pageGates: {1: page1Gate, 2: page2Gate},
        );
        await pumpPage(tester, controller);

        await tester.tap(find.text('Months'));
        await settle(tester);
        final targetMonth = controller.timeline.firstWhere(
          (m) =>
              (m.startIndex ?? 0) <= 100 && (m.startIndex ?? 0) + m.count > 100,
        );
        final targetStart = targetMonth.startIndex!;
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

        page1Gate.complete();
        page2Gate.complete();
        await settle(tester);

        final targetTile = find.byKey(
          ValueKey('photo_tile_sd1:photos/p$targetStart.jpg'),
        );
        expect(
          targetTile,
          findsOneWidget,
          reason:
              'target photo should remain on screen after sparse pages load',
        );
        final topY = tester.getTopLeft(targetTile).dy;
        expect(topY, inInclusiveRange(0, 400));
      },
    );

    testWidgets(
      'selection mode in sparse library toggles Select all and forces Days (#4564)',
      (tester) async {
        final controller = _timelineController(
          total: 300,
          mtimeOf: (i) => _secondsAt(DateTime(2025, 10 - i ~/ 30, 15)),
          pageGates: {for (var p = 1; p < 6; p++) p: Completer<void>()},
        );
        await pumpPage(tester, controller);
        expect(controller.photos, hasLength(300));
        expect(controller.selectablePhotoCount, 50);

        await tester.tap(find.text('Years'));
        await settle(tester);
        expect(find.byKey(const ValueKey('photo_years_view')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('photos_select')));
        await settle(tester);
        expect(find.byType(FileSelectionBar), findsOneWidget);
        expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
        expect(find.byKey(const ValueKey('photos_zoom')), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('file_selection_toggle_all')),
        );
        await settle(tester);
        expect(controller.selectedIds.length, controller.selectablePhotoCount);
        expect(find.text('Deselect all'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('file_selection_toggle_all')),
        );
        await settle(tester);
        expect(controller.selectedIds, isEmpty);
        expect(find.text('Select all'), findsOneWidget);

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
        final controller = _timelineController(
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

        await tester.tap(find.text('Years'));
        await settle(tester);
        expect(find.text(expectedError), findsOneWidget);
        expect(find.byType(PhotosEmptyState), findsNothing);

        await tester.tap(find.text('Months'));
        await settle(tester);
        expect(find.text(expectedError), findsOneWidget);
        expect(find.byType(PhotosEmptyState), findsNothing);
      },
    );

    testWidgets(
      'All category with repeated month/year has unique keys and jumps to tapped section (#4564)',
      (tester) async {
        final controller = _timelineController(
          total: 20,
          mtimeOf: (i) => _secondsAt(
            i < 10 ? DateTime(2025, 3, 15) : DateTime(2024, 12, 15),
          ),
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

        await tester.tap(find.text('Years'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('photo_year_2025')), findsOneWidget);
        expect(find.byKey(const ValueKey('photo_year_2025_1')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('photo_year_2025_1')));
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('photo_month_2025-03_1')),
          findsOneWidget,
        );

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
        final controller = _timelineController(
          total: 60,
          mtimeOf: (i) => _secondsAt(DateTime(2025, 10 - i ~/ 10, 15)),
          deviceAssets: [
            AssetEntity(id: 'undated_dev', typeInt: 1, width: 1, height: 1),
          ],
        );
        await pumpPage(tester, controller);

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

        await controller.setSort(PhotoSortField.added, PhotoSortOrder.asc);
        await settle(tester);
        expect(
          tester
              .widget<PhotoTimelineScrubber>(find.byType(PhotoTimelineScrubber))
              .value,
          0,
        );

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
        final controller = _timelineController(
          total: 150,
          mtimeOf: (i) => _secondsAt(base.subtract(Duration(days: i))),
          pageGates: {1: page1Gate, 2: page2Gate},
        );
        await pumpPage(tester, controller);

        final scrubber = find.byKey(const ValueKey('photo_timeline_scrubber'));
        await tester.tap(scrubber);
        await tester.pump();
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

        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(PhotoZoomView),
            matching: find.byType(Scrollable),
          ),
        );
        scrollable.position.jumpTo(0);
        await settle(tester);
        expect(scrollable.position.pixels, 0);

        page1Gate.complete();
        page2Gate.complete();
        await settle(tester);
        expect(scrollable.position.pixels, 0);
      },
    );

    testWidgets(
      'Add photos from an album in Months view resets zoom to Days (#4564)',
      (tester) async {
        final controller = _timelineController(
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

    testWidgets(
      'rapid zoom toggles keep the final zoom level cleanly (#4564)',
      (tester) async {
        final controller = _timelineController(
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
      },
    );
  });
}
