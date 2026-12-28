import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/look_back_controller.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/recently_deleted_controller.dart';
import 'package:quark/models/look_back.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_media_type_counts.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_timeline.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark_widgets/quark_widgets.dart';

import 'fake_events_channel.dart';
import 'fake_thumbnail_store.dart';
import 'tap_target_guidelines.dart' show setViewport;

/// One photo of the synthetic library.
typedef SyntheticPhoto = ({String name, Color color, int side, int mtime});

/// Summary metrics produced by one [PhotosScaleScrollHarness.run] pass.
class PhotosScaleScrollResult {
  /// Creates a run summary.
  const PhotosScaleScrollResult({
    required this.label,
    required this.photoCount,
    required this.rounds,
    required this.viewportWidth,
    required this.viewportHeight,
    required this.tilesVerified,
    required this.uniqueListingPages,
    required this.thumbnailFetches,
    required this.fetchesPerRound,
    required this.slowestResolveMs,
  });

  /// Scenario label (for example `phone`, `desktop`, `chrome`, or `ios`).
  final String label;

  /// Number of photos in the synthetic library.
  final int photoCount;

  /// Number of bottom-and-back fling rounds completed.
  final int rounds;

  /// Logical viewport width in dp.
  final double viewportWidth;

  /// Logical viewport height in dp.
  final double viewportHeight;

  /// Total tile pixel checks performed across all stops.
  final int tilesVerified;

  /// Number of distinct listing offsets fetched during the run.
  final int uniqueListingPages;

  /// Total thumbnail fetches recorded by [FakeThumbnailStore] (0 on web, where
  /// thumbnails load through the browser's `NetworkImage` path).
  final int thumbnailFetches;

  /// Thumbnail fetches recorded in each round (zeros on web).
  final List<int> fetchesPerRound;

  /// The longest any stop took to show every tile its own picture, in
  /// milliseconds.
  final int slowestResolveMs;

  /// Serializes the run metrics for JSON reporting.
  Map<String, dynamic> toJson() => {
    'label': label,
    'photoCount': photoCount,
    'rounds': rounds,
    'viewportWidth': viewportWidth,
    'viewportHeight': viewportHeight,
    'tilesVerified': tilesVerified,
    'uniqueListingPages': uniqueListingPages,
    'thumbnailFetches': thumbnailFetches,
    'fetchesPerRound': fetchesPerRound,
    'slowestResolveMs': slowestResolveMs,
  };
}

/// Shared harness for the Photos scale-scroll journey (#3484, #4670).
///
/// Used by both the widget test (`test/pages/photos_page_scale_scroll_test.dart`)
/// and the Chrome/iOS integration test
/// (`integration_test/photos_scale_scroll_test.dart`) so library generation,
/// cache limits, fling sequences, and visual/correctness assertions live in
/// one place with zero duplication.
///
/// Kept free of `dart:io` so it compiles cleanly for Chrome web as well as
/// iOS and the Dart VM.
class PhotosScaleScrollHarness {
  /// Creates a harness for [count] synthetic photos.
  PhotosScaleScrollHarness({
    required this.count,
    this.rounds = defaultRounds,
    this.cacheImages = defaultCacheImages,
    this.cacheBytes = defaultCacheBytes,
    this.liveEngine = false,
    Duration? resolveWithin,
  }) : assert(count > 0),
       resolveWithin =
           resolveWithin ??
           (liveEngine ? liveResolveWithin : defaultResolveWithin),
       library = buildSyntheticLibrary(count) {
    timeline = buildTimeline(library);
  }

  /// How many times the grid is flung to the bottom and back.
  static const int defaultRounds = 3;

  /// The image cache's caps while the grid scrolls: small enough that tiles
  /// leaving the screen lose their decoded pictures mid-fling.
  static const int defaultCacheImages = 100;
  static const int defaultCacheBytes = 20 << 20;

  /// How long a tile on screen may show its placeholder before it has to show
  /// its own picture.
  static const Duration defaultResolveWithin = Duration(seconds: 2);

  /// [defaultResolveWithin] for a [liveEngine] run. That one measures the real
  /// clock, reading back every tile's pixels included, and a shared CI
  /// runner's Simulator took 2.4 s over the first screen (#5211). A tile that
  /// is stuck still fails; how long tiles really took is
  /// [PhotosScaleScrollResult.slowestResolveMs].
  static const Duration liveResolveWithin = Duration(seconds: 10);

  /// The photo_manager channel denied in tests so the page settles without
  /// prompting for device photo permissions.
  static const MethodChannel photoManagerChannel = MethodChannel(
    'com.fluttercandies/photo_manager',
  );

  /// Number of photos in [library].
  final int count;

  /// Number of down-and-back fling rounds to run.
  final int rounds;

  /// Image cache maximum decoded entry count during the run.
  final int cacheImages;

  /// Image cache maximum byte size during the run.
  final int cacheBytes;

  /// Maximum allowed time for every visible tile to resolve after a fling.
  final Duration resolveWithin;

  /// True when running under `IntegrationTestWidgetsFlutterBinding` (real
  /// wall clock and real engine frames); false under the fake-clock widget
  /// test binding.
  final bool liveEngine;

  /// The seeded synthetic library, newest first.
  final List<SyntheticPhoto> library;

  /// Month counts for [library], newest first, matching `GET /photos/timeline`.
  late final PhotoTimelineResponse timeline;

  /// Every listing request made during the current [run], by offset.
  final List<int> listed = <int>[];

  /// The longest any stop of the current [run] took to show every tile.
  Duration _slowestResolve = Duration.zero;

  final Map<String, Uint8List> _pngCache = <String, Uint8List>{};
  final Map<String, Uri> _dataUriCache = <String, Uri>{};

  /// Installs the mock `photo_manager` method channel handler so the page
  /// settles without touching native photo permissions.
  static void installChannelMocks() {
    if (kIsWeb) return;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          photoManagerChannel,
          (_) async => throw MissingPluginException(),
        );
  }

  /// Clears the mock `photo_manager` method channel handler.
  static void uninstallChannelMocks() {
    if (kIsWeb) return;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(photoManagerChannel, null);
  }

  /// Builds the seeded synthetic library of [count] photos, newest first: a
  /// spread of shooting days from 2022 into 2026 (~20 photos per day), a
  /// unique non-black color per photo, and sides from 8 to 512 px.
  static List<SyntheticPhoto> buildSyntheticLibrary(int count) {
    final random = math.Random(3484);
    final from = DateTime(2022).millisecondsSinceEpoch ~/ 1000;
    final to = DateTime(2026, 12).millisecondsSinceEpoch ~/ 1000;
    final days = [
      for (var d = 0; d < math.max(1, count ~/ 20); d++)
        from + random.nextInt(to - from),
    ];
    final stamps = [
      for (var i = 0; i < count; i++)
        days[random.nextInt(days.length)] + random.nextInt(8 * 3600),
    ]..sort((a, b) => b.compareTo(a));
    return [
      for (var i = 0; i < count; i++)
        (
          name: 'p$i.png',
          color: colorOf(i),
          side: i % 97 == 0 ? 512 : const [8, 24, 64][i % 3],
          mtime: stamps[i],
        ),
    ];
  }

  /// A color for photo [i] that no other of the first 262,144 photos shares:
  /// six bits of a scrambled [i] per channel, each lifted clear of black.
  static Color colorOf(int i) {
    final bits = (i * 0x9E3779B1) & 0x3FFFF;
    int channel(int shift) => 64 + ((bits >> shift) & 0x3F) * 3;
    return Color.fromARGB(255, channel(0), channel(6), channel(12));
  }

  /// Computes the library's month counts, newest first, as
  /// `GET /photos/timeline` returns them.
  static PhotoTimelineResponse buildTimeline(List<SyntheticPhoto> library) {
    final months = <({int year, int month, int count})>[];
    for (final photo in library) {
      final date = DateTime.fromMillisecondsSinceEpoch(photo.mtime * 1000);
      final last = months.isEmpty ? null : months.last;
      if (last != null && last.year == date.year && last.month == date.month) {
        months.last = (
          year: last.year,
          month: last.month,
          count: last.count + 1,
        );
      } else {
        months.add((year: date.year, month: date.month, count: 1));
      }
    }
    return PhotoTimelineResponse(months: months, total: library.length);
  }

  /// Pure-Dart encoder producing a valid RFC 2083 1-bit indexed-color solid
  /// [color] PNG of dimensions [side] x [side].
  ///
  /// Running synchronously in pure Dart avoids creating 10,000 offscreen GPU
  /// surfaces during startup and works identically on the Dart VM, Chrome
  /// CanvasKit, and iOS Impeller.
  static Uint8List encodeSolidPng(Color color, int side) {
    assert(side > 0);
    final r = (color.r * 255).round().clamp(0, 255);
    final g = (color.g * 255).round().clamp(0, 255);
    final b = (color.b * 255).round().clamp(0, 255);

    final rowBytes = (side + 7) >> 3;
    final rawLen = side * (1 + rowBytes);
    final idatPayload = _zlibZeroBytes(rawLen);

    final ihdr = Uint8List(13);
    final ihdrView = ByteData.sublistView(ihdr);
    ihdrView.setUint32(0, side);
    ihdrView.setUint32(4, side);
    ihdr[8] = 1; // 1-bit depth
    ihdr[9] = 3; // indexed color (PLTE)
    ihdr[10] = 0; // deflate compression
    ihdr[11] = 0; // adaptive filter method
    ihdr[12] = 0; // no interlace

    final plte = Uint8List.fromList([r, g, b]);

    final out = BytesBuilder(copy: false);
    out.add(const [137, 80, 78, 71, 13, 10, 26, 10]); // PNG signature
    _writeChunk(out, const [0x49, 0x48, 0x44, 0x52], ihdr); // IHDR
    _writeChunk(out, const [0x50, 0x4C, 0x54, 0x45], plte); // PLTE
    _writeChunk(out, const [0x49, 0x44, 0x41, 0x54], idatPayload); // IDAT
    _writeChunk(out, const [0x49, 0x45, 0x4E, 0x44], Uint8List(0)); // IEND
    return out.takeBytes();
  }

  /// The colors at the middle and near the four corners of [image].
  ///
  /// The corners are read an eighth of the way in, not on the outermost pixel:
  /// the iOS Simulator on a CI runner resizes a wide picture with a filter
  /// that blends its first row and column into transparency (#5211).
  static Future<List<Color>?> samplesOf(ui.Image image) async {
    final bytes = await image.toByteData();
    if (bytes == null) return null;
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

    final dx = w ~/ 8, dy = h ~/ 8;
    return [
      at(w ~/ 2, h ~/ 2),
      at(dx, dy),
      at(w - 1 - dx, dy),
      at(dx, h - 1 - dy),
      at(w - 1 - dx, h - 1 - dy),
    ];
  }

  /// Lazily encodes and caches the PNG bytes for photo [name].
  Uint8List pngFor(String name) => _pngCache.putIfAbsent(name, () {
    final photo = library[indexOfName(name)];
    return encodeSolidPng(photo.color, photo.side);
  });

  /// Lazily encodes and caches a `data:image/png,...` URI for [name], used on
  /// Chrome web where `CacheManagerImage` loads through `NetworkImage`.
  ///
  /// Percent-encoded rather than base64, because [PhotosController] adds a
  /// `?v=` version to every thumbnail URL. In a data URI that is more data: it
  /// makes base64 invalid, while here it is bytes after the end of the PNG,
  /// which decoders ignore. Every byte is escaped so none reads as a `?`.
  Uri dataUriFor(String name) => _dataUriCache.putIfAbsent(name, () {
    final data = StringBuffer('data:image/png,');
    for (final byte in pngFor(name)) {
      data.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
    return Uri.parse(data.toString());
  });

  /// The photo file name a thumbnail [url] asks for.
  static String nameOfUrl(String url) => Uri.parse(url).pathSegments.last;

  /// The numeric index encoded in a synthetic photo file [name] (`p<n>.png`).
  static int indexOfName(String name) =>
      int.parse(name.substring(1, name.indexOf('.')));

  /// Builds a [PhotosController] backed by [library] and [timeline].
  PhotosController buildController() => PhotosController(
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
          final end = limit == 0 ? count : (offset + limit).clamp(0, count);
          return wire.PaginatedPhotosResponse(
            photos: [
              for (final photo in library.sublist(offset, end))
                wire.PhotoItem(
                  relPath: '/photos/${photo.name}',
                  fileName: photo.name,
                  size: 1,
                  mtime: photo.mtime,
                  serial: '',
                ),
            ],
            total: count,
            offset: offset,
            limit: limit,
          );
        },
    getPhotoTimeline:
        ({
          sort = PhotoSortField.added,
          order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => timeline,
    getRecentPhotos:
        ({
          int offset = 0,
          int limit = 0,
          sort = PhotoSortField.added,
          order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => wire.PaginatedPhotosResponse(
          photos: const [],
          total: 0,
          offset: offset,
          limit: limit,
        ),
    getMediaTypeCounts: () async => PhotoMediaTypeCounts.empty,
    activeHost: () => 'quark.local',
    listFavoriteKeys: () async => <String>{},
    loadDeviceAssets: () async => [],
    listAlbums: ({bool tree = true}) async => [],
    listDevices: () async => [],
    thumbnailUrl: (path, {serial, size}) {
      if (kIsWeb) {
        final name = path.split('/').last;
        return dataUriFor(name);
      }
      return Uri.parse('http://quark.local$apiBasePath/thumbnails$path');
    },
  );

  /// Builds a [PhotosPage] with synthetic controllers so no real network
  /// requests are triggered in either widget or real-engine integration runs.
  PhotosPage buildPage() => PhotosPage(
    controller: buildController(),
    recentlyDeleted: RecentlyDeletedController(
      listDevices: () async => [],
      listPhotos: (_) async => [],
    ),
    photoTags: PhotoTagsController(listTags: () async => []),
    lookBack: LookBackController(
      getLookBack: () async =>
          const LookBackResponse(enabled: false, photos: []),
    ),
  );

  /// Runs the full scale-scroll journey and asserts every correctness
  /// invariant.
  ///
  /// [onFlingStart] runs right before the fling rounds begin (after initial
  /// layout settles) and [onFlingEnd] runs right after the final round ends,
  /// allowing integration tests to scope `FrameTiming` collection strictly to
  /// the scroll passes.
  Future<PhotosScaleScrollResult> run(
    WidgetTester tester, {
    required String label,
    Size? viewportSize,
    Future<void> Function()? onFlingStart,
    Future<void> Function()? onFlingEnd,
  }) async {
    listed.clear();
    _slowestResolve = Duration.zero;

    // The page's periodic refresh reloads what it holds by design; disable it
    // so every listing request during the flings is driven by scrolling.
    final interval = AppSettings.instance.refreshInterval.value;
    AppSettings.instance.refreshInterval.value = 0;
    addTearDown(() => AppSettings.instance.refreshInterval.value = interval);

    // Keep the event WebSocket quiet so no reconnect or resync reloads the
    // grid during the test.
    EventsService.connectChannel = (uri, {headers}) =>
        FakeChannel(opened: false);
    addTearDown(() {
      EventsService.instance.stop();
      EventsService.connectChannel = connectLocalTrustWsDefault;
    });

    // Replace ThumbnailCacheManager.instance without reading it first: reading
    // the lazy static field initializes a real CacheManager that hits
    // path_provider.
    final store = FakeThumbnailStore((url) => pngFor(nameOfUrl(url)));
    ThumbnailCacheManager.instance = store;

    if (viewportSize != null) {
      setViewport(tester, viewportSize);
    }

    final maxImages = imageCache.maximumSize;
    final maxBytes = imageCache.maximumSizeBytes;
    imageCache
      ..clear()
      ..clearLiveImages()
      ..maximumSize = cacheImages
      ..maximumSizeBytes = cacheBytes;
    addTearDown(() {
      imageCache
        ..clear()
        ..clearLiveImages()
        ..maximumSize = maxImages
        ..maximumSizeBytes = maxBytes;
    });

    await tester.pumpWidget(MaterialApp(home: buildPage()));
    await _settle(tester, frames: 30);

    final scrollableFinder = find
        .ancestor(
          of: find.byType(PhotoGridTile).first,
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scrollableFinder).position;
    final effectiveSize =
        viewportSize ?? tester.getSize(find.byType(PhotosPage));
    final minExtent = effectiveSize.height * math.min(20, count / 100);
    expect(position.maxScrollExtent, greaterThan(minExtent));

    var tilesVerified = 0;
    tilesVerified += await _expectEveryTileOwnPicture(
      tester,
      scrollableFinder,
      '$label: first screen',
    );

    final atStart = {...listed};
    final startCount = listed.length;
    final startHeaders = find
        .byWidgetPredicate(_isSectionHeader)
        .evaluate()
        .length;
    final startTiles = find.byType(PhotoGridTile).evaluate().length;
    final maxStartPages = effectiveSize.width > 600 ? 6 : 4;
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
      allOf(greaterThan(0), lessThan(effectiveSize.width > 600 ? 140 : 80)),
      reason: '$label: built $startTiles tiles on open',
    );

    if (onFlingStart != null) {
      await onFlingStart();
    }

    final perRound = <int>[];
    try {
      for (var round = 1; round <= rounds; round++) {
        final before = store.fetched.length;
        await _fling(tester, scrollableFinder, position, down: true);
        tilesVerified += await _expectEveryTileOwnPicture(
          tester,
          scrollableFinder,
          '$label: round $round, bottom',
        );
        _expectHeaderMatchesTiles(
          tester,
          scrollableFinder,
          '$label: round $round, bottom',
        );
        await _fling(tester, scrollableFinder, position, down: false);
        tilesVerified += await _expectEveryTileOwnPicture(
          tester,
          scrollableFinder,
          '$label: round $round, top',
        );
        perRound.add(store.fetched.length - before);

        // At rest, nothing is asked for again and again.
        final resting = store.fetched.length;
        await _settle(tester, frames: liveEngine ? 20 : 60);
        if (!kIsWeb) {
          expect(
            store.fetched.length,
            resting,
            reason:
                '$label: round $round: thumbnails keep being fetched at rest',
          );
        }
      }
    } finally {
      if (onFlingEnd != null) {
        await onFlingEnd();
      }
    }

    if (!kIsWeb) {
      // The cache really was too small: pictures were evicted and fetched
      // again.
      if (count > cacheImages) {
        final perName = <String, int>{};
        for (final url in store.fetched) {
          perName.update(nameOfUrl(url), (n) => n + 1, ifAbsent: () => 1);
        }
        expect(perName.values.where((n) => n > 1), isNotEmpty);
      }
      // Each pass fetches what it passes, no more as the rounds go on.
      for (final (i, fetched) in perRound.indexed.skip(1)) {
        expect(
          fetched,
          lessThanOrEqualTo(perRound.first * 3 ~/ 2),
          reason:
              '$label: round ${i + 1} fetched $fetched thumbnails, round 1 '
              '${perRound.first}',
        );
      }
    }

    // Scrolling asks for each remaining listing page lazily, and at most once
    // however often it comes back (#3365, #4669).
    final scrolled = listed.sublist(startCount);
    if (count > 6 * PhotosController.pageSize) {
      expect(
        scrolled,
        isNotEmpty,
        reason: '$label: scrolling did not load remaining pages lazily',
      );
    }
    expect(
      scrolled.where(atStart.contains),
      isEmpty,
      reason: '$label: pages loaded at start were asked for again: $scrolled',
    );
    expect(
      scrolled.toSet(),
      hasLength(scrolled.length),
      reason: '$label: listing offsets asked for more than once: $scrolled',
    );
    expect(tester.takeException(), isNull);

    return PhotosScaleScrollResult(
      label: label,
      photoCount: count,
      rounds: rounds,
      viewportWidth: effectiveSize.width,
      viewportHeight: effectiveSize.height,
      tilesVerified: tilesVerified,
      uniqueListingPages: listed.toSet().length,
      thumbnailFetches: store.fetched.length,
      fetchesPerRound: perRound,
      slowestResolveMs: _slowestResolve.inMilliseconds,
    );
  }

  /// Lets real decoding and futures run, [frames] frames at a time.
  Future<void> _settle(WidgetTester tester, {int frames = 10}) async {
    for (var i = 0; i < frames; i++) {
      if (!liveEngine) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Rect _screen(WidgetTester tester) =>
      Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);

  Rect _visibleGridArea(WidgetTester tester, Finder scrollable) =>
      tester.getRect(scrollable).intersect(_screen(tester));

  /// The tiles wholly visible inside the photo grid, top to bottom.
  List<Element> _onScreen(WidgetTester tester, Finder scrollable) {
    final area = _visibleGridArea(tester, scrollable);
    return [
      for (final element in find.byType(PhotoGridTile).evaluate())
        if (_rectOf(element) case final rect
            when area.contains(rect.topLeft) &&
                area.contains(rect.bottomRight - const Offset(1, 1)))
          element,
    ];
  }

  /// What a tile is painting: null while it shows its placeholder, else the
  /// sampled colors of its picture.
  Future<List<Color>?> _painted(WidgetTester tester, Element tile) async {
    final raw = collectAllElementsFrom(
      tile,
      skipOffstage: true,
    ).map((element) => element.widget).whereType<RawImage>();
    if (raw.isEmpty) return null;
    final image = raw.single.image;
    if (image == null) return null;
    return liveEngine
        ? samplesOf(image)
        : tester.runAsync<List<Color>?>(() => samplesOf(image));
  }

  /// Fails on any tile on screen that paints black or another photo's
  /// picture, or that still shows its placeholder [resolveWithin] after
  /// the grid came to rest. Returns the count of verified tiles.
  Future<int> _expectEveryTileOwnPicture(
    WidgetTester tester,
    Finder scrollable,
    String where,
  ) async {
    var simulatedElapsed = Duration.zero;
    final wallClock = liveEngine ? (Stopwatch()..start()) : null;
    while (true) {
      final unresolved = <String>[];
      final tiles = _onScreen(tester, scrollable);
      expect(tiles, isNotEmpty, reason: '$where: no tiles on screen');
      for (final tile in tiles) {
        final name = (tile.widget as PhotoGridTile).item.name;
        final colors = await _painted(tester, tile);
        if (colors == null) {
          unresolved.add(name);
          continue;
        }
        final own = library[indexOfName(name)].color;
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
      final elapsed = wallClock?.elapsed ?? simulatedElapsed;
      if (elapsed > _slowestResolve) _slowestResolve = elapsed;
      if (unresolved.isEmpty) {
        // Tells a slow run from a stuck one in the device log.
        if (liveEngine) debugPrint('PHOTOS_SCALE_PROGRESS=$where');
        return tiles.length;
      }
      expect(
        elapsed,
        lessThan(resolveWithin),
        reason:
            '$where: ${unresolved.length} tiles still unresolved after '
            '$resolveWithin: ${unresolved.take(8).join(', ')}',
      );
      await _settle(tester, frames: 6);
      simulatedElapsed += const Duration(milliseconds: 16 * 6);
    }
  }

  /// Fails unless the pinned header is the header of the section whose
  /// photos pass under it: the first tile reaching below its bottom edge.
  void _expectHeaderMatchesTiles(
    WidgetTester tester,
    Finder scrollable,
    String where,
  ) {
    final headers = find.byWidgetPredicate(_isSectionHeader);
    final scrollTop = tester.getTopLeft(scrollable).dy;
    double top(Element e) => _rectOf(e).top;
    final inViewport =
        headers.evaluate().where((h) => top(h) >= scrollTop - 1).toList()
          ..sort((a, b) => top(a).compareTo(top(b)));
    final pinned = inViewport.isNotEmpty
        ? inViewport.first
        : (headers.evaluate().where((h) => top(h) >= 0).toList()
                ..sort((a, b) => top(a).compareTo(top(b))))
              .first;
    final edge = _rectOf(pinned).bottom + 1;
    final under = [
      for (final element in find.byType(PhotoGridTile).evaluate())
        if (_rectOf(element) case final rect
            when rect.top <= edge && rect.bottom > edge)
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
  /// it gets there.
  Future<void> _fling(
    WidgetTester tester,
    Finder scrollable,
    ScrollPosition position, {
    required bool down,
  }) async {
    bool there() => down
        ? position.pixels >= position.maxScrollExtent
        : position.pixels <= position.minScrollExtent;
    final area = _visibleGridArea(tester, scrollable);
    final dragDistance = math.min(600.0, area.height * 0.75);
    final maxFlings = math.max(200, count ~/ 20);
    for (var i = 0; i < maxFlings && !there(); i++) {
      await tester.flingFrom(
        area.center,
        Offset(0, down ? -dragDistance : dragDistance),
        20000,
      );
      if (liveEngine) {
        for (
          var frame = 0;
          frame < 24 && position.isScrollingNotifier.value && !there();
          frame++
        ) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      } else {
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
    }
    // Let overscroll springs (such as iOS BouncingScrollPhysics) settle back
    // to rest before inspecting headers and tiles.
    if (liveEngine) {
      for (
        var frame = 0;
        frame < 60 && position.isScrollingNotifier.value;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
    expect(there(), isTrue, reason: 'the grid never got to the end');
  }
}

/// Where [element] is on screen, read off its own render box: a finder would
/// search the whole widget tree for it, once per tile per look (#5785).
Rect _rectOf(Element element) {
  final box = element.renderObject! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

Finder _of(Element element) => find.byElementPredicate((e) => e == element);

bool _isSectionHeader(Widget w) =>
    w.key is ValueKey<String> &&
    (w.key! as ValueKey<String>).value.startsWith('photo_grid_section_');

bool _isBlack(Color c) =>
    (c.r * 255).round() < 16 &&
    (c.g * 255).round() < 16 &&
    (c.b * 255).round() < 16;

/// Encodes [length] zero bytes as a valid zlib stream using uncompressed
/// DEFLATE stored blocks (RFC 1950 + RFC 1951).
Uint8List _zlibZeroBytes(int length) {
  const maxBlock = 0xFFFF;
  final out = BytesBuilder(copy: false);
  // Zlib header: CM=8 (DEFLATE), CINFO=7 (32K window), FCHECK=1 (0x7801 % 31 == 0).
  out.add(const [0x78, 0x01]);
  var remaining = length;
  while (true) {
    final chunk = remaining > maxBlock ? maxBlock : remaining;
    remaining -= chunk;
    final isFinal = remaining == 0;
    final nlen = (~chunk) & 0xFFFF;
    out.add([
      isFinal ? 0x01 : 0x00,
      chunk & 0xFF,
      (chunk >> 8) & 0xFF,
      nlen & 0xFF,
      (nlen >> 8) & 0xFF,
    ]);
    if (chunk > 0) {
      out.add(Uint8List(chunk));
    }
    if (isFinal) break;
  }
  // Adler-32 of `length` zero bytes: s1 stays 1, s2 increments by 1 per byte.
  final s2 = length % 65521;
  final adler = (s2 << 16) | 1;
  out.add([
    (adler >> 24) & 0xFF,
    (adler >> 16) & 0xFF,
    (adler >> 8) & 0xFF,
    adler & 0xFF,
  ]);
  return out.takeBytes();
}

void _writeChunk(BytesBuilder out, List<int> type, Uint8List data) {
  final header = Uint8List(4);
  ByteData.sublistView(header).setUint32(0, data.length);
  out.add(header);
  out.add(type);
  out.add(data);
  var crc = 0xFFFFFFFF;
  for (final byte in type) {
    crc = _crc32Table[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  for (final byte in data) {
    crc = _crc32Table[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  crc ^= 0xFFFFFFFF;
  final trailer = Uint8List(4);
  ByteData.sublistView(trailer).setUint32(0, crc);
  out.add(trailer);
}

final List<int> _crc32Table = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : (c >> 1);
  }
  return c;
}, growable: false);
