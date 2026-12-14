import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_timeline.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_thumbnail_store.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// How many photos the synthetic library holds. CI runs 2,000; the full
/// 10,000 the ticket names runs with
/// `flutter test --dart-define=PHOTOS_SCALE_COUNT=10000 <this file>`.
const _count = int.fromEnvironment('PHOTOS_SCALE_COUNT', defaultValue: 2000);

/// How many times the grid is flung to the bottom and back.
const _rounds = 3;

/// The image cache's caps while the grid scrolls: small enough that tiles
/// leaving the screen lose their decoded pictures mid-fling.
const _cacheImages = 100;
const _cacheBytes = 20 << 20;

/// How long a tile on screen may show its placeholder before it has to show
/// its own picture.
const _resolveWithin = Duration(seconds: 2);

/// One photo of the synthetic library.
typedef _Photo = ({String name, Color color, int side, int mtime});

/// The library, newest first: a seeded spread of shooting days from 2022
/// into 2026, about twenty photos each as a real library clusters, a color of
/// its own per photo that no other photo shares and that is never near
/// black, and sides from 8 to 512 pixels so some pictures are large.
final List<_Photo> _library = () {
  final random = math.Random(3484);
  final from = DateTime(2022).millisecondsSinceEpoch ~/ 1000;
  final to = DateTime(2026, 12).millisecondsSinceEpoch ~/ 1000;
  final days = [
    for (var d = 0; d < math.max(1, _count ~/ 20); d++)
      from + random.nextInt(to - from),
  ];
  final stamps = [
    for (var i = 0; i < _count; i++)
      days[random.nextInt(days.length)] + random.nextInt(8 * 3600),
  ]..sort((a, b) => b.compareTo(a));
  return [
    for (var i = 0; i < _count; i++)
      (
        name: 'p$i.png',
        color: _colorOf(i),
        side: i % 97 == 0 ? 512 : const [8, 24, 64][i % 3],
        mtime: stamps[i],
      ),
  ];
}();

/// A color for photo [i] that no other of the first 262,144 photos shares:
/// six bits of a scrambled [i] per channel, each lifted clear of black.
Color _colorOf(int i) {
  final bits = (i * 0x9E3779B1) & 0x3FFFF;
  int channel(int shift) => 64 + ((bits >> shift) & 0x3F) * 3;
  return Color.fromARGB(255, channel(0), channel(6), channel(12));
}

/// The library's months, newest first, as `GET /photos/timeline` counts
/// them, so the grid sizes every section before its photos arrive.
PhotoTimelineResponse _timeline() {
  final months = <({int year, int month, int count})>[];
  for (final photo in _library) {
    final date = DateTime.fromMillisecondsSinceEpoch(photo.mtime * 1000);
    final last = months.isEmpty ? null : months.last;
    if (last != null && last.year == date.year && last.month == date.month) {
      months.last = (year: last.year, month: last.month, count: last.count + 1);
    } else {
      months.add((year: date.year, month: date.month, count: 1));
    }
  }
  return PhotoTimelineResponse(months: months, total: _count);
}

Future<Uint8List> _png(Color color, int side) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(side, side);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

/// The photo file name a thumbnail [url] asks for.
String _nameOf(String url) => Uri.parse(url).pathSegments.last;

int _indexOf(String name) => int.parse(name.substring(1, name.indexOf('.')));

/// The colors at the middle and four corners of [image].
Future<List<Color>> _samples(ui.Image image) async {
  final bytes = (await image.toByteData())!;
  final w = image.width, h = image.height;
  Color at(int x, int y) {
    final offset = (y * w + x) * 4;
    return Color.fromARGB(
      bytes.getUint8(offset + 3),
      bytes.getUint8(offset),
      bytes.getUint8(offset + 1),
      bytes.getUint8(offset + 2),
    );
  }

  return [
    at(w ~/ 2, h ~/ 2),
    at(0, 0),
    at(w - 1, 0),
    at(0, h - 1),
    at(w - 1, h - 1),
  ];
}

/// Finds exactly [element].
Finder _of(Element element) => find.byElementPredicate((e) => e == element);

/// Whether [w] is a section header, by the grid's documented key prefix.
bool _isSectionHeader(Widget w) =>
    w.key is ValueKey<String> &&
    (w.key! as ValueKey<String>).value.startsWith('photo_grid_section_');

bool _isBlack(Color c) =>
    (c.r * 255).round() < 16 &&
    (c.g * 255).round() < 16 &&
    (c.b * 255).round() < 16;

/// #3484: a library thousands of photos deep, flung to the bottom and back
/// three times while the image cache is held too small to keep what leaves
/// the screen, shows every tile its own picture: never black (#3366), never a
/// neighbor's, never a placeholder for longer than [_resolveWithin]. Scrolling
/// back asks neither for listing pages nor for thumbnails in a loop, and the
/// pinned section header is the one over the photos under it.
///
/// #3349's test proves the same for 300 photos and one scroll; this one
/// carries it to the scale where real fling physics, cache extents and
/// eviction across month sections are what #3366 needed.
void main() {
  // The test platform is Android, so the page also asks photo_manager for the
  // device library; denying it lets the page settle.
  const photoManager = MethodChannel('com.fluttercandies/photo_manager');
  TestWidgetsFlutterBinding.ensureInitialized();
  final images = <String, Uint8List>{};
  setUp(() => SharedPreferences.setMockInitialValues({}));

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

  /// Every listing request, by offset.
  final listed = <int>[];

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
          listed.add(offset);
          final end = limit == 0 ? _count : (offset + limit).clamp(0, _count);
          return wire.PaginatedPhotosResponse(
            photos: [
              for (final photo in _library.sublist(offset, end))
                wire.PhotoItem(
                  relPath: '/photos/${photo.name}',
                  fileName: photo.name,
                  size: 1,
                  mtime: photo.mtime,
                  serial: '',
                ),
            ],
            total: _count,
            offset: offset,
            limit: limit,
          );
        },
    getPhotoTimeline:
        ({
          sort = PhotoSortField.added,
          order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => _timeline(),
    activeHost: () => 'quark.local',
    listFavoriteKeys: () async => <String>{},
    loadDeviceAssets: () async => [],
    listAlbums: ({bool tree = true}) async => [],
    listDevices: () async => [],
    thumbnailUrl: (path, {serial, size}) =>
        Uri.parse('http://quark.local/api/v0/thumbnails$path'),
    searchFiles: null,
  );

  /// Lets real decoding and the fake store's futures run, [frames] frames at
  /// a time.
  Future<void> settle(WidgetTester tester, {int frames = 10}) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Rect screen(WidgetTester tester) =>
      Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);

  /// The tiles wholly on screen, top to bottom.
  List<Element> onScreen(WidgetTester tester) {
    final area = screen(tester);
    final tiles = [
      for (final element in find.byType(PhotoGridTile).evaluate())
        if (area.contains(tester.getTopLeft(_of(element))) &&
            area.contains(
              tester.getBottomRight(_of(element)) - const Offset(1, 1),
            ))
          element,
    ];
    return tiles;
  }

  /// What a tile is painting: null while it shows its placeholder, else the
  /// sampled colors of its picture.
  Future<List<Color>?> painted(WidgetTester tester, Element tile) async {
    final raw = find.descendant(of: _of(tile), matching: find.byType(RawImage));
    if (raw.evaluate().isEmpty) return null;
    final image = tester.widget<RawImage>(raw).image;
    if (image == null || image.debugDisposed) return null;
    return tester.runAsync(() => _samples(image));
  }

  /// Fails on any tile on screen that paints black or another photo's
  /// picture, or that still shows its placeholder [_resolveWithin] after
  /// the grid came to rest.
  Future<void> expectEveryTileOwnPicture(
    WidgetTester tester,
    String where,
  ) async {
    var elapsed = Duration.zero;
    while (true) {
      final unresolved = <String>[];
      final tiles = onScreen(tester);
      expect(tiles, isNotEmpty, reason: '$where: no tiles on screen');
      for (final tile in tiles) {
        final name = (tile.widget as PhotoGridTile).item.name;
        final colors = await painted(tester, tile);
        if (colors == null) {
          unresolved.add(name);
          continue;
        }
        final own = _library[_indexOf(name)].color;
        expect(
          colors.where(_isBlack),
          isEmpty,
          reason: '$where: $name paints black',
        );
        expect(
          colors,
          everyElement(own),
          reason: "$where: $name shows another photo's picture",
        );
      }
      if (unresolved.isEmpty) return;
      expect(
        elapsed,
        lessThan(_resolveWithin),
        reason:
            '$where: ${unresolved.length} tiles still unresolved after '
            '$_resolveWithin: ${unresolved.take(8).join(', ')}',
      );
      await settle(tester, frames: 6);
      elapsed += const Duration(milliseconds: 16 * 6);
    }
  }

  /// Fails unless the pinned header is the header of the section whose
  /// photos pass under it: the first tile reaching below its bottom edge.
  void expectHeaderMatchesTiles(WidgetTester tester, String where) {
    final headers = find.byWidgetPredicate(_isSectionHeader);
    double top(Element e) => tester.getTopLeft(_of(e)).dy;
    final pinned =
        (headers.evaluate().where((h) => top(h) >= 0).toList()
              ..sort((a, b) => top(a).compareTo(top(b))))
            .first;
    final edge = tester.getBottomLeft(_of(pinned)).dy + 1;
    final under = [
      for (final element in find.byType(PhotoGridTile).evaluate())
        if (top(element) <= edge &&
            tester.getBottomLeft(_of(element)).dy > edge)
          element,
    ];
    // Another header right under it, pushing it out: nothing to compare.
    if (under.isEmpty) return;
    final own = find.descendant(
      of: find
          .ancestor(
            of: _of(under.first),
            matching: find.byType(SliverMainAxisGroup),
          )
          .first,
      matching: headers,
    );
    expect(
      own.evaluate().first.widget.key,
      pinned.widget.key,
      reason:
          '$where: the pinned header names another date than the photos '
          'under it',
    );
  }

  /// Flings the grid to its bottom when [down], else its top, at the
  /// fastest speed the physics take, and again from wherever it stops, until
  /// it gets there. The bottom moves as pages load and their days split into
  /// sections, so it is read again after every fling. Frames run while the
  /// grid moves, with real decoding let through every few, so pictures load
  /// and are evicted mid-fling.
  Future<void> fling(
    WidgetTester tester,
    ScrollPosition position, {
    required bool down,
  }) async {
    bool there() => down
        ? position.pixels >= position.maxScrollExtent
        : position.pixels <= position.minScrollExtent;
    for (var i = 0; i < 200 && !there(); i++) {
      await tester.flingFrom(
        screen(tester).center,
        Offset(0, down ? -600 : 600),
        20000,
      );
      for (
        var frame = 0;
        frame < 60 && position.isScrollingNotifier.value;
        frame++
      ) {
        if (frame % 3 == 0) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 1)),
          );
        }
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    expect(there(), isTrue, reason: 'the grid never got to the end');
  }

  Future<ScrollPosition> pumpPage(
    WidgetTester tester,
    FakeThumbnailStore store,
    Size size,
  ) async {
    if (images.isEmpty) {
      await tester.runAsync(() async {
        for (final photo in _library) {
          images[photo.name] = await _png(photo.color, photo.side);
        }
      });
    }
    ThumbnailCacheManager.instance = store;
    setViewport(tester, size);
    final maxImages = imageCache.maximumSize;
    final maxBytes = imageCache.maximumSizeBytes;
    imageCache
      ..clear()
      ..clearLiveImages()
      ..maximumSize = _cacheImages
      ..maximumSizeBytes = _cacheBytes;
    addTearDown(() {
      imageCache
        ..clear()
        ..clearLiveImages()
        ..maximumSize = maxImages
        ..maximumSizeBytes = maxBytes;
    });
    await tester.pumpWidget(
      MaterialApp(home: PhotosPage(controller: library())),
    );
    await settle(tester, frames: 30);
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
    testWidgets('$label: $_count photos flung to the bottom and back '
        '$_rounds times show every tile its own picture', (tester) async {
      listed.clear();
      // The page's periodic refresh reloads what it holds by design; off, so
      // every listing request during the flings is one a scroll made.
      final interval = AppSettings.instance.refreshInterval.value;
      AppSettings.instance.refreshInterval.value = 0;
      addTearDown(() => AppSettings.instance.refreshInterval.value = interval);
      final store = FakeThumbnailStore((url) => images[_nameOf(url)]!);
      final position = await pumpPage(tester, store, size);
      expect(position.maxScrollExtent, greaterThan(size.height * 20));

      await expectEveryTileOwnPicture(tester, 'first screen');
      final atStart = {...listed};
      final startCount = listed.length;
      final startHeaders = find
          .byWidgetPredicate(_isSectionHeader)
          .evaluate()
          .length;
      final startTiles = find.byType(PhotoGridTile).evaluate().length;
      final maxStartPages = size.width > 600 ? 6 : 4;
      expect(
        atStart.length,
        lessThanOrEqualTo(maxStartPages),
        reason: '$label: requested too many pages on open: $atStart',
      );
      expect(
        atStart,
        everyElement(lessThan(6 * PhotosController.pageSize)),
        reason: '$label: requested off-screen page on open: $atStart',
      );
      expect(
        startHeaders,
        allOf(greaterThan(0), lessThan(20)),
        reason: '$label: built $startHeaders headers on open',
      );
      expect(
        startTiles,
        allOf(greaterThan(0), lessThan(size.width > 600 ? 140 : 80)),
        reason: '$label: built $startTiles tiles on open',
      );
      final perRound = <int>[];
      for (var round = 1; round <= _rounds; round++) {
        final before = store.fetched.length;
        await fling(tester, position, down: true);
        await expectEveryTileOwnPicture(tester, 'round $round, bottom');
        expectHeaderMatchesTiles(tester, 'round $round, bottom');
        await fling(tester, position, down: false);
        await expectEveryTileOwnPicture(tester, 'round $round, top');
        perRound.add(store.fetched.length - before);

        // At rest, nothing is asked for again and again.
        final resting = store.fetched.length;
        await settle(tester, frames: 60);
        expect(
          store.fetched.length,
          resting,
          reason: 'round $round: thumbnails keep being fetched at rest',
        );
      }

      // The cache really was too small: pictures were evicted and fetched
      // again.
      final perName = <String, int>{};
      for (final url in store.fetched) {
        perName.update(_nameOf(url), (n) => n + 1, ifAbsent: () => 1);
      }
      expect(perName.values.where((n) => n > 1), isNotEmpty);
      // Each pass fetches what it passes, no more as the rounds go on.
      for (final (i, fetched) in perRound.indexed.skip(1)) {
        expect(
          fetched,
          lessThanOrEqualTo(perRound.first * 3 ~/ 2),
          reason:
              'round ${i + 1} fetched $fetched thumbnails, round 1 '
              '${perRound.first}',
        );
      }

      // Scrolling asks for each remaining listing page lazily, and at most once
      // however often it comes back (#3365, #4669).
      final scrolled = listed.sublist(startCount);
      expect(
        scrolled,
        isNotEmpty,
        reason: '$label: scrolling did not load remaining pages lazily',
      );
      expect(
        scrolled.where(atStart.contains),
        isEmpty,
        reason: 'pages loaded at start were asked for again: $scrolled',
      );
      expect(
        scrolled.toSet(),
        hasLength(scrolled.length),
        reason: 'listing offsets asked for more than once: $scrolled',
      );
      expect(tester.takeException(), isNull);
    });
  }
}
