import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/file_browser_cache.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/paginated_photos_response.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/utils/listing_snapshot_config.dart';
import 'package:quark/utils/photo_grid_config.dart';
import 'package:quark_widgets/quark_widgets.dart' show PanoramaKind;

import '../support/memory_listing_snapshot_store.dart';

PhotoItem _photo(int i) => PhotoItem(
  relPath: 'camera/$i.jpg',
  fileName: '$i.jpg',
  size: 1,
  mtime: 0,
  serial: 'sd1',
);

void main() {
  var scope = 'quark-a';
  late PhotosListCache cache;

  CachedPhotoPage? peek({
    PhotoSortField sort = PhotoSortField.added,
    PhotoSortOrder order = PhotoSortOrder.desc,
  }) => cache.photos(sort: sort, order: order);

  void put(int count, {int? total}) => cache.putPhotos(
    [for (var i = 0; i < count; i++) _photo(i)],
    total: total ?? count,
    sort: PhotoSortField.added,
    order: PhotoSortOrder.desc,
  );

  setUp(() {
    scope = 'quark-a';
    cache = PhotosListCache(scope: () => scope);
  });

  test('has nothing to show before the first put', () {
    expect(peek(), isNull);
    expect(cache.favoriteKeys, isNull);
  });

  test('a put is shown by the next peek, with the Quark\'s total', () {
    put(3, total: 60);

    expect(peek()!.photos.map((p) => p.fileName), ['0.jpg', '1.jpg', '2.jpg']);
    expect(peek()!.total, 60);
  });

  test('a put keeps how many dates the Quark had still to read (#3356)', () {
    cache.putPhotos(
      [_photo(0)],
      total: 1,
      sort: PhotoSortField.taken,
      order: PhotoSortOrder.desc,
      pendingDates: 1,
    );

    expect(
      cache
          .photos(sort: PhotoSortField.taken, order: PhotoSortOrder.desc)!
          .pendingDates,
      1,
    );
    put(1);
    expect(peek()!.pendingDates, 0);
  });

  test('a put replaces the one before it', () {
    put(3);
    put(1);

    expect(peek()!.photos, hasLength(1));
  });

  test('photos kept in one order are not shown under another', () {
    put(3);

    expect(peek(order: PhotoSortOrder.asc), isNull);
    expect(peek(sort: PhotoSortField.name), isNull);
    expect(peek(), isNotNull);
  });

  test('keeps no more than the cap, and still the whole total', () {
    put(PhotoGridConfig.maxCachedPhotos + 5);

    final page = peek()!;
    expect(page.photos, hasLength(PhotoGridConfig.maxCachedPhotos));
    expect(page.photos.first.fileName, '0.jpg');
    expect(page.total, PhotoGridConfig.maxCachedPhotos + 5);
  });

  test('favorites are replaced whole and updated one at a time', () {
    cache.putFavoriteKeys({'a', 'b'});
    cache.setFavorite('c', isFavorite: true);
    cache.setFavorite('a', isFavorite: false);

    expect(cache.favoriteKeys, {'b', 'c'});

    cache.putFavoriteKeys({'z'});
    expect(cache.favoriteKeys, {'z'});
  });

  test('a favorite toggled before any were listed is not a whole list', () {
    cache.setFavorite('a', isFavorite: true);

    expect(cache.favoriteKeys, isNull);
  });

  test('what it hands out cannot change what it holds', () {
    final keys = {'a'};
    cache.putFavoriteKeys(keys);
    keys.add('b');

    expect(cache.favoriteKeys, {'a'});
    expect(() => cache.favoriteKeys!.add('c'), throwsUnsupportedError);
  });

  test('another Quark or account never sees this one\'s photos', () {
    put(3);
    cache.putFavoriteKeys({'a'});
    scope = 'quark-b';

    expect(peek(), isNull);
    expect(cache.favoriteKeys, isNull);

    // And coming back does not bring them back: the other Quark may have
    // been used in between.
    scope = 'quark-a';
    expect(peek(), isNull);
  });

  test('clear forgets everything', () {
    put(3);
    cache.putFavoriteKeys({'a'});

    cache.clear();

    expect(peek(), isNull);
    expect(cache.favoriteKeys, isNull);
  });

  test('dropPhotos forgets a marked photo and counts it out (#4487)', () {
    put(3, total: 60);

    cache.dropPhotos([
      (serial: 'sd1', relPath: '/camera/1.jpg'),
      // Another drive's photo at the same path stays.
      (serial: '', relPath: 'camera/2.jpg'),
    ]);

    expect(peek()!.photos.map((p) => p.fileName), ['0.jpg', '2.jpg']);
    expect(peek()!.total, 59);
  });

  test('dropPhotos with nothing kept keeps nothing', () {
    cache.dropPhotos([(serial: 'sd1', relPath: 'camera/1.jpg')]);

    expect(peek(), isNull);
  });

  test('dropPhotos removes matching keys from favoriteKeys too', () {
    put(3, total: 3);
    cache.putFavoriteKeys({
      'sd1:camera/1.jpg',
      'sd1:camera/2.jpg',
      ':camera/1.jpg',
    });

    cache.dropPhotos([(serial: 'sd1', relPath: '/camera/1.jpg')]);

    expect(cache.favoriteKeys, {'sd1:camera/2.jpg', ':camera/1.jpg'});
  });

  test('dropPhotos removes favoriteKeys even when no photo page is cached', () {
    cache.putFavoriteKeys({'sd1:camera/1.jpg', 'sd1:camera/2.jpg'});

    cache.dropPhotos([(serial: 'sd1', relPath: 'camera/1.jpg')]);

    expect(cache.favoriteKeys, {'sd1:camera/2.jpg'});
  });

  // What a cold launch shows before the first listing answers (#1781).
  group('listing snapshot', () {
    late MemoryListingSnapshotStore store;
    String? diskScope;

    PhotosListCache launch() => PhotosListCache(
      scope: () => scope,
      store: store,
      diskScope: () => diskScope,
    );

    setUp(() {
      store = MemoryListingSnapshotStore();
      diskScope = 'quark\u0000ada';
    });

    test('the first page and favorites are there after the next launch '
        'hydrates', () async {
      launch()
        ..putPhotos(
          [
            const PhotoItem(
              relPath: 'camera/pano.jpg',
              fileName: 'pano.jpg',
              size: 9,
              mtime: 7,
              serial: 'sd1',
              hasLiveVideo: true,
              takenAt: 1700000000,
              rotationQuarters: 1,
              keyFrameVersion: 'k1',
              isVideo: true,
              duration: Duration(seconds: 3),
              stackId: 's1',
              stackKind: 'burst',
              projection: PanoramaKind.panorama,
            ),
            _photo(1),
          ],
          total: 40,
          sort: PhotoSortField.taken,
          order: PhotoSortOrder.asc,
          pendingDates: 2,
        )
        ..putFavoriteKeys({'sd1:camera/1.jpg'});
      await pumpEventQueue();

      final relaunched = launch();
      expect(relaunched.favoriteKeys, isNull);
      await relaunched.hydrate();

      final page = relaunched.photos(
        sort: PhotoSortField.taken,
        order: PhotoSortOrder.asc,
      )!;
      expect(page.total, 40);
      expect(page.pendingDates, 2);
      expect(page.photos.map((p) => p.relPath), [
        'camera/pano.jpg',
        'camera/1.jpg',
      ]);
      final pano = page.photos.first;
      expect(pano.hasLiveVideo, isTrue);
      expect(pano.takenAt, 1700000000);
      expect(pano.rotationQuarters, 1);
      expect(pano.keyFrameVersion, 'k1');
      expect(pano.isVideo, isTrue);
      expect(pano.duration, const Duration(seconds: 3));
      expect(pano.stackId, 's1');
      expect(pano.stackKind, 'burst');
      expect(pano.projection, PanoramaKind.panorama);
      // Shown only under the sort it arrived in, as in memory.
      expect(
        relaunched.photos(
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNull,
      );
      expect(relaunched.favoriteKeys, {'sd1:camera/1.jpg'});
    });

    test('another account sees nothing, and the snapshot is gone', () async {
      launch().putPhotos(
        [_photo(1)],
        total: 1,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );
      await pumpEventQueue();

      diskScope = 'quark\u0000grace';
      final relaunched = launch();
      await relaunched.hydrate();

      expect(
        relaunched.photos(
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNull,
      );
      expect(store.snapshots, isEmpty);
    });

    test('with nobody signed in nothing is written or read', () async {
      diskScope = null;
      launch().putFavoriteKeys({'sd1:camera/1.jpg'});
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
      final relaunched = launch();
      await relaunched.hydrate();
      expect(relaunched.favoriteKeys, isNull);
    });

    test('signing out clears it with the Files snapshot', () async {
      launch().putFavoriteKeys({'sd1:camera/1.jpg'});
      await pumpEventQueue();
      ({String host, String username})? account = (
        host: 'quark',
        username: 'ada',
      );
      final changes = _Changes();
      final files = FileBrowserCache(
        store: store,
        account: () => account,
        accountChanges: changes,
      )..get('');

      account = null;
      changes.fire();
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
      expect(files.get(''), isNull);
    });

    test('a dropped photo stays dropped on the next launch', () async {
      final first = launch()
        ..putPhotos(
          [_photo(1), _photo(2)],
          total: 2,
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        )
        ..putFavoriteKeys({'sd1:camera/1.jpg'});
      first.dropPhotos([(serial: 'sd1', relPath: 'camera/1.jpg')]);
      await pumpEventQueue();

      final relaunched = launch();
      await relaunched.hydrate();

      final page = relaunched.photos(
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      )!;
      expect(page.photos.map((p) => p.relPath), ['camera/2.jpg']);
      expect(page.total, 1);
      expect(relaunched.favoriteKeys, isEmpty);
    });

    test('a photo dropped while the snapshot is read is not brought '
        'back', () async {
      launch().putPhotos(
        [_photo(1)],
        total: 1,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );
      await pumpEventQueue();

      final relaunched = launch();
      final hydrating = relaunched.hydrate();
      relaunched.dropPhotos([(serial: 'sd1', relPath: 'camera/1.jpg')]);
      await hydrating;
      await pumpEventQueue();

      expect(
        relaunched.photos(
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNull,
      );
      final again = launch();
      await again.hydrate();
      expect(
        again.photos(sort: PhotoSortField.added, order: PhotoSortOrder.desc),
        isNull,
      );
    });

    test('a page fetched this session wins over the snapshot', () async {
      launch().putPhotos(
        [_photo(1)],
        total: 1,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );
      await pumpEventQueue();

      final relaunched = launch();
      final hydrating = relaunched.hydrate();
      relaunched.putPhotos(
        [_photo(5), _photo(6)],
        total: 2,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );
      await hydrating;

      expect(
        relaunched
            .photos(sort: PhotoSortField.added, order: PhotoSortOrder.desc)!
            .photos
            .map((p) => p.relPath),
        ['camera/5.jpg', 'camera/6.jpg'],
      );
    });

    test('a malformed snapshot is deleted and ignored', () async {
      store.snapshots['photos'] = (
        scope: 'quark\u0000ada',
        encoded: '{"sort": "sideways", "order": "desc", "photos": []}',
      );

      final cache = launch();
      await cache.hydrate();
      await pumpEventQueue();

      expect(
        cache.photos(sort: PhotoSortField.added, order: PhotoSortOrder.desc),
        isNull,
      );
      expect(store.snapshots, isEmpty);
    });

    test('too many favorites to write are left out, the photos kept', () async {
      launch()
        ..putPhotos(
          [_photo(1)],
          total: 1,
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        )
        ..putFavoriteKeys({
          for (var i = 0; i <= ListingSnapshotConfig.maxFavoriteKeys; i++)
            'sd1:camera/$i.jpg',
        });
      await pumpEventQueue();

      final relaunched = launch();
      await relaunched.hydrate();

      expect(relaunched.favoriteKeys, isNull);
      expect(
        relaunched.photos(
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNotNull,
      );
    });

    test('the snapshot holds the listing fields and nothing else', () async {
      launch().putPhotos(
        [_photo(1)],
        total: 1,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );
      await pumpEventQueue();

      expect(
        store.snapshots['photos']!.encoded,
        '{"sort":"added","order":"desc","total":1,"pendingDates":0,'
        '"photos":[{"relPath":"camera/1.jpg","fileName":"1.jpg","size":1,'
        '"mtime":0,"serial":"sd1"}]}',
      );
    });

    test('a cache without a store writes nothing', () async {
      PhotosListCache(scope: () => scope).putFavoriteKeys({'a'});
      await pumpEventQueue();
      expect(store.snapshots, isEmpty);
    });
  });
}

class _Changes extends ChangeNotifier {
  void fire() => notifyListeners();
}
