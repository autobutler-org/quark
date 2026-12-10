import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/utils/error_text.dart';

/// #1746: the sample library is hand-listed Dart pointing at bundled files, so
/// the two can drift apart silently — a renamed asset would only show up as a
/// grey tile in a demo. These pin the catalog to the bundle, and the demo
/// controller to the catalog.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final photos = DemoPhotosService.photos;

  // The test platform is Android, so the controller also asks photo_manager
  // for the device library. With no plugin behind the channel that call never
  // answers; failing it leaves the device list empty.
  const photoManager = MethodChannel('com.fluttercandies/photo_manager');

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

  tearDown(() => AppSettings.instance.setDemoMode(false));

  test('every listed photo is a bundled asset', () async {
    expect(photos, isNotEmpty);
    for (final photo in photos) {
      expect(photo.relPath, startsWith('${DemoPhotosService.assetDir}/'));
      expect(photo.relPath, endsWith('/${photo.fileName}'));
      final bytes = await DemoPhotosService.loadBytes(photo.relPath);
      expect(bytes, isNotEmpty, reason: '${photo.relPath} is not bundled');
    }
  });

  test('every photo carries the demo serial', () {
    for (final photo in photos) {
      expect(photo.serial, DemoPhotosService.deviceSerial);
    }
  });

  test(
    'a single page covers the whole library, newest first by default (#2509)',
    () async {
      final response = await DemoPhotosService.getPhotos();

      // The catalog above is listed oldest first; the default sort is
      // added/desc, the same default the real endpoint applies.
      expect(response.photos, photos.reversed.toList());
      expect(response.total, photos.length);
      expect(response.offset, 0);
      expect(response.limit, greaterThanOrEqualTo(photos.length));
    },
  );

  test('getPhotos matches a file name before paging (#3523)', () async {
    final lake = await DemoPhotosService.getPhotos(
      filter: const PhotoFilter(q: ' Lake '),
    );
    expect(lake.photos.map((p) => p.fileName), ['mountain-lake.jpg']);
    expect(lake.total, 1);

    final blank = await DemoPhotosService.getPhotos(
      filter: const PhotoFilter(q: '   '),
    );
    expect(blank.total, photos.length);

    final allNames = [
      for (final photo in photos)
        if (photo.fileName.toLowerCase().contains('a')) photo.fileName,
    ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    expect(allNames.length, greaterThan(2));

    final first = await DemoPhotosService.getPhotos(
      filter: const PhotoFilter(q: 'a'),
      sort: PhotoSortField.name,
      order: PhotoSortOrder.asc,
      offset: 0,
      limit: 2,
    );
    expect(first.total, allNames.length);
    expect(first.offset, 0);
    expect(first.photos.map((p) => p.fileName), allNames.take(2));

    final next = await DemoPhotosService.getPhotos(
      filter: const PhotoFilter(q: 'A'),
      sort: PhotoSortField.name,
      order: PhotoSortOrder.asc,
      offset: 2,
      limit: 2,
    );
    expect(next.total, allNames.length);
    expect(next.photos.map((p) => p.fileName), allNames.skip(2).take(2));
  });

  // #3567: Demo mode's stars and tags narrow the samples on the device.
  test('the sample stars and tags filter the library and albums', () async {
    final water = (await DemoPhotosService.listTags()).firstWhere(
      (tag) => tag.name == 'water',
    );
    final byTag = PhotoFilter(tagIds: [water.id]);

    final tagged = await DemoPhotosService.getPhotos(filter: byTag);
    expect(tagged.total, water.count);

    final narrowed = await DemoPhotosService.getPhotos(
      filter: byTag.copyWith(favorites: true, q: 'LAKE'),
    );
    expect(narrowed.photos.map((p) => p.fileName), ['mountain-lake.jpg']);

    final months = await DemoPhotosService.getPhotoTimeline(filter: byTag);
    expect(months.total, water.count);

    final hiking = DemoPhotosService.listAlbumItems(
      DemoPhotosService.hikingAlbumId,
      filter: byTag,
    );
    expect(hiking.map((item) => item.relPath), [
      '${DemoPhotosService.assetDir}/mountain-lake.jpg',
    ]);
  });

  test('a tag applied in Demo mode filters at once', () async {
    final coffee = photos.firstWhere((p) => p.fileName == 'coffee.jpg');
    final target = (
      serial: DemoPhotosService.deviceSerial,
      relPath: coffee.relPath,
    );

    final applied = await DemoPhotosService.applyTags(
      [target],
      add: ['Morning'],
    );
    final id = applied.tags.single.id;
    addTearDown(() => DemoPhotosService.deleteTag(id));
    final byTag = PhotoFilter(tagIds: [id]);

    final listed = await DemoPhotosService.getPhotos(filter: byTag);
    expect(listed.photos.map((p) => p.fileName), ['coffee.jpg']);
    final onPhoto = await DemoPhotosService.listTagsOnPhoto(target);
    expect(onPhoto.map((tag) => tag.name), ['Morning']);

    await DemoPhotosService.applyTags([target], remove: [id]);
    expect((await DemoPhotosService.getPhotos(filter: byTag)).total, 0);
  });

  test('getPhotos honors an explicit sort and order (#2509)', () async {
    final oldestFirst = await DemoPhotosService.getPhotos(
      sort: PhotoSortField.added,
      order: PhotoSortOrder.asc,
    );
    expect(oldestFirst.photos, photos);

    final byName = await DemoPhotosService.getPhotos(
      sort: PhotoSortField.name,
      order: PhotoSortOrder.asc,
    );
    final expectedNames = [...photos.map((p) => p.fileName)]
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    expect(byName.photos.map((p) => p.fileName).toList(), expectedNames);
  });

  test('albums only ever point at listed photos', () {
    final albums = DemoPhotosService.albums();
    final relPaths = photos.map((p) => p.relPath).toSet();

    expect(albums, isNotEmpty);
    for (final album in albums) {
      expect(album.id, isNegative, reason: 'a demo id must not collide');
      final items = DemoPhotosService.listAlbumItems(album.id);
      expect(items.length, album.itemCount, reason: album.name);
      for (final item in items) {
        expect(item.albumId, album.id);
        expect(item.deviceSerial, DemoPhotosService.deviceSerial);
        expect(relPaths, contains(item.relPath));
      }
    }
  });

  test('the favorites album mirrors the favorite keys', () {
    final favorites = DemoPhotosService.albums().singleWhere(
      (a) => a.isFavorites,
    );
    final items = DemoPhotosService.listAlbumItems(favorites.id);

    expect(
      items.map((i) => DemoPhotosService.selectionKey(i.relPath)).toSet(),
      DemoPhotosService.favoriteKeys(),
    );
  });

  test(
    'a star moves a photo into Favorites, and taking it off moves it out',
    () async {
      PhotoAlbum favorites() =>
          DemoPhotosService.albums().singleWhere((a) => a.isFavorites);
      Set<String> items() => {
        for (final item in DemoPhotosService.listAlbumItems(favorites().id))
          item.relPath,
      };
      final starred = DemoPhotosService.favoriteKeys();
      final photo = photos.firstWhere(
        (p) => !starred.contains(DemoPhotosService.selectionKey(p.relPath)),
      );
      final before = favorites().itemCount;
      // The stars are static, so a failure midway must not leak into the rest.
      addTearDown(() async {
        final key = DemoPhotosService.selectionKey(photo.relPath);
        if ((await DemoPhotosService.listFavoriteKeys()).contains(key)) {
          await DemoPhotosService.toggleFavorite(relPath: photo.relPath);
        }
      });

      expect(
        await DemoPhotosService.toggleFavorite(relPath: photo.relPath),
        isTrue,
      );
      expect(items(), contains(photo.relPath));
      expect(favorites().itemCount, before + 1);

      expect(
        await DemoPhotosService.toggleFavorite(relPath: photo.relPath),
        isFalse,
      );
      expect(items(), isNot(contains(photo.relPath)));
      expect(favorites().itemCount, before);
    },
  );

  test('an unknown album is empty rather than an error', () {
    expect(DemoPhotosService.listAlbumItems(42), isEmpty);
  });

  test('listAlbumItems honors an explicit sort and order (#2509)', () {
    final items = DemoPhotosService.listAlbumItems(
      DemoPhotosService.summerTripAlbumId,
      sort: PhotoSortField.name,
      order: PhotoSortOrder.asc,
    );
    final names = items.map((i) => i.relPath.split('/').last).toList();
    final expected = [...names]
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    expect(names, expected);

    final reversed = DemoPhotosService.listAlbumItems(
      DemoPhotosService.summerTripAlbumId,
      sort: PhotoSortField.name,
      order: PhotoSortOrder.desc,
    );
    expect(
      reversed.map((i) => i.relPath.split('/').last).toList(),
      names.reversed.toList(),
    );
  });

  test('album items sort by when each sample was taken (#2592)', () {
    final items = DemoPhotosService.listAlbumItems(
      DemoPhotosService.summerTripAlbumId,
      sort: PhotoSortField.taken,
      order: PhotoSortOrder.asc,
    );
    final taken = [for (final item in items) item.takenAt!];
    expect(taken, [...taken]..sort());
    // Every sample shares one date added, so only the capture date orders
    // them.
    expect(taken.toSet().length, taken.length);
  });

  group('PhotosController.demo', () {
    test('shows the whole catalog, starred as listed', () async {
      final controller = PhotosController.demo();
      addTearDown(controller.dispose);

      await controller.refresh();

      final shown = controller.photos.where((p) => p.isRemote).toList();
      expect(shown.length, photos.length);
      expect(controller.hasMore, isFalse);
      expect(controller.quarkUnreachable, isFalse);
      expect({
        for (final p in shown)
          if (p.isFavorite) p.id,
      }, DemoPhotosService.favoriteKeys());
      expect(
        controller.albums.map((a) => a.name),
        containsAll(DemoPhotosService.albums().map((a) => a.name)),
      );
      for (final p in shown) {
        expect(
          controller.thumbnailUrl(p.id)!.scheme,
          DemoPhotosService.assetScheme,
        );
      }
    });

    test('starring a sample photo stays local and flips back', () async {
      final controller = PhotosController.demo();
      addTearDown(controller.dispose);
      await controller.refresh();
      final id = controller.photos.firstWhere((p) => !p.isFavorite).id;

      await controller.toggleFavorite(id);
      expect(controller.photos.firstWhere((p) => p.id == id).isFavorite, true);

      await controller.toggleFavorite(id);
      expect(controller.photos.firstWhere((p) => p.id == id).isFavorite, false);
    });

    test('refuses album changes with readable copy', () async {
      final controller = PhotosController.demo();
      addTearDown(controller.dispose);
      await controller.refresh();
      const refusal = Errors.demoModeReadOnly;
      final readable = isA<MessageException>().having(
        (e) => Errors.message(e, 'change the album'),
        'message',
        refusal,
      );

      await expectLater(controller.createAlbum('New'), throwsA(readable));
      await expectLater(controller.renameAlbum(-2, 'X'), throwsA(readable));
      await expectLater(controller.deleteAlbum(-2), throwsA(readable));

      controller.toggleSelection(controller.photos.first.id);
      final outcome = await controller.addSelectedToAlbum(-2);
      expect(outcome.added, 0);
      expect(outcome.failed, 1);
      expect(Errors.message(outcome.error, 'add photos'), refusal);
    });
  });
}
