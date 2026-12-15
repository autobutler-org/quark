import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/utils/listing_snapshot_config.dart';

import '../support/memory_listing_snapshot_store.dart';

PhotoAlbum _album(int id) => PhotoAlbum(
  id: id,
  name: 'Album $id',
  createdAt: DateTime(2024),
  updatedAt: DateTime(2024),
  itemCount: 0,
);

PhotoAlbumItem _item(int albumId, int i) => PhotoAlbumItem(
  id: i,
  albumId: albumId,
  deviceSerial: 'sd1',
  relPath: 'camera/$i.jpg',
  addedAt: DateTime(2024),
);

void main() {
  var scope = 'quark-a';
  late AlbumsCache cache;

  List<PhotoAlbumItem>? peek(
    int albumId, {
    PhotoSortField sort = PhotoSortField.added,
    PhotoSortOrder order = PhotoSortOrder.desc,
  }) => cache.items(albumId, sort: sort, order: order);

  void put(int albumId, int count) => cache.putItems(
    albumId,
    [for (var i = 0; i < count; i++) _item(albumId, i)],
    sort: PhotoSortField.added,
    order: PhotoSortOrder.desc,
  );

  setUp(() {
    scope = 'quark-a';
    cache = AlbumsCache(scope: () => scope);
  });

  test('has nothing to show before the first put', () {
    expect(cache.albums, isNull);
    expect(peek(1), isNull);
  });

  test('a put is shown by the next peek', () {
    cache.putAlbums([_album(1), _album(2)]);
    put(1, 2);

    expect(cache.albums!.map((a) => a.id), [1, 2]);
    expect(peek(1)!.map((i) => i.relPath), ['camera/0.jpg', 'camera/1.jpg']);
  });

  test('a put replaces the one before it', () {
    cache.putAlbums([_album(1), _album(2)]);
    cache.putAlbums([_album(3)]);
    put(1, 3);
    put(1, 1);

    expect(cache.albums!.single.id, 3);
    expect(peek(1), hasLength(1));
  });

  test('each album keeps its own items', () {
    put(1, 1);
    put(2, 3);

    expect(peek(1), hasLength(1));
    expect(peek(2), hasLength(3));
    expect(peek(3), isNull);
  });

  test('items kept in one order are not shown under another', () {
    put(1, 3);

    expect(peek(1, order: PhotoSortOrder.asc), isNull);
    expect(peek(1, sort: PhotoSortField.name), isNull);
    expect(peek(1), isNotNull);
  });

  test('dropping the albums leaves every album\'s items', () {
    cache.putAlbums([_album(1)]);
    put(1, 1);

    cache.dropAlbums();

    expect(cache.albums, isNull);
    expect(peek(1), hasLength(1));
  });

  test('dropping one album\'s items leaves the rest', () {
    cache.putAlbums([_album(1), _album(2)]);
    put(1, 1);
    put(2, 1);

    cache.dropItems(1);

    expect(peek(1), isNull);
    expect(peek(2), hasLength(1));
    expect(cache.albums, hasLength(2));
  });

  test('dropping items with no album drops every album\'s', () {
    cache.putAlbums([_album(1), _album(2)]);
    put(1, 1);
    put(2, 1);

    cache.dropItems();

    expect(peek(1), isNull);
    expect(peek(2), isNull);
    expect(cache.albums, hasLength(2));
  });

  test('what it hands out cannot change what it holds', () {
    final albums = [_album(1)];
    final items = [_item(1, 0)];
    cache.putAlbums(albums);
    cache.putItems(
      1,
      items,
      sort: PhotoSortField.added,
      order: PhotoSortOrder.desc,
    );
    albums.add(_album(2));
    items.add(_item(1, 1));

    expect(cache.albums, hasLength(1));
    expect(peek(1), hasLength(1));
    expect(() => cache.albums!.add(_album(3)), throwsUnsupportedError);
    expect(() => peek(1)!.add(_item(1, 2)), throwsUnsupportedError);
  });

  test('another Quark or account never sees this one\'s albums', () {
    cache.putAlbums([_album(1)]);
    put(1, 1);
    scope = 'quark-b';

    expect(cache.albums, isNull);
    expect(peek(1), isNull);

    // And coming back does not bring them back: the other Quark may have
    // been used in between.
    scope = 'quark-a';
    expect(cache.albums, isNull);
    expect(peek(1), isNull);
  });

  test('clear forgets everything', () {
    cache.putAlbums([_album(1)]);
    put(1, 1);

    cache.clear();

    expect(cache.albums, isNull);
    expect(peek(1), isNull);
  });

  // What a cold launch shows before the first listing answers (#1781).
  group('listing snapshot', () {
    late MemoryListingSnapshotStore store;
    String? diskScope;

    AlbumsCache launch() => AlbumsCache(
      scope: () => scope,
      store: store,
      diskScope: () => diskScope,
    );

    setUp(() {
      store = MemoryListingSnapshotStore();
      diskScope = 'quark\u0000ada';
    });

    test('the album tree is there after the next launch hydrates', () async {
      final tree = [
        PhotoAlbum(
          id: 1,
          name: 'Trips',
          createdAt: DateTime.utc(2024, 1, 2),
          updatedAt: DateTime.utc(2024, 3, 4),
          itemCount: 12,
          autoAdd: const AutoAddRule(tags: ['beach']),
          autoAddPaused: true,
          cover: (deviceSerial: 'sd1', relPath: 'camera/1.jpg'),
          children: [
            PhotoAlbum(
              id: 2,
              name: 'Lisbon',
              parentId: 1,
              createdAt: DateTime.utc(2024),
              updatedAt: DateTime.utc(2024),
              itemCount: 3,
            ),
          ],
        ),
        PhotoAlbum(
          id: 3,
          name: 'Favorites',
          smartType: 'favorites',
          createdAt: DateTime.utc(2024),
          updatedAt: DateTime.utc(2024),
          itemCount: 0,
        ),
        PhotoAlbum(
          id: 4,
          name: 'Videos',
          smartType: 'videos',
          rules: const CollectionRules(fileTypes: ['mp4']),
          createdAt: DateTime.utc(2024),
          updatedAt: DateTime.utc(2024),
          itemCount: 0,
        ),
      ];
      launch()
        ..putAlbums(tree)
        ..putItems(
          1,
          [_item(1, 0)],
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        );
      await pumpEventQueue();

      final relaunched = launch();
      expect(relaunched.albums, isNull);
      await relaunched.hydrate();

      final albums = relaunched.albums!;
      expect(albums.map((a) => a.toJson()), tree.map((a) => a.toJson()));
      expect(albums.first.children.single.name, 'Lisbon');
      expect(albums.first.cover?.relPath, 'camera/1.jpg');
      expect(albums.first.autoAdd?.tags, ['beach']);
      expect(albums[1].isFavorites, isTrue);
      expect(albums[2].rules?.fileTypes, ['mp4']);
      // An album's items stay in memory only.
      expect(
        relaunched.items(
          1,
          sort: PhotoSortField.added,
          order: PhotoSortOrder.desc,
        ),
        isNull,
      );
      expect(store.snapshots.keys, ['albums']);
    });

    test('another account sees nothing, and the snapshot is gone', () async {
      launch().putAlbums([_album(1)]);
      await pumpEventQueue();

      diskScope = 'other\u0000ada';
      final relaunched = launch();
      await relaunched.hydrate();

      expect(relaunched.albums, isNull);
      expect(store.snapshots, isEmpty);
    });

    test('dropping the tree drops the snapshot', () async {
      final cache = launch()..putAlbums([_album(1)]);
      await pumpEventQueue();

      cache.dropAlbums();
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
    });

    test('a tree dropped while the snapshot is read is not brought '
        'back', () async {
      launch().putAlbums([_album(1)]);
      await pumpEventQueue();

      final relaunched = launch();
      final hydrating = relaunched.hydrate();
      relaunched.dropAlbums();
      await hydrating;

      expect(relaunched.albums, isNull);
    });

    test('a tree too big to write is not written', () async {
      final cache = launch()..putAlbums([_album(1)]);
      await pumpEventQueue();

      cache.putAlbums([
        for (var i = 0; i <= ListingSnapshotConfig.maxAlbums; i++) _album(i),
      ]);
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
      expect(cache.albums, hasLength(ListingSnapshotConfig.maxAlbums + 1));
    });

    test('a malformed snapshot is deleted and ignored', () async {
      store.snapshots['albums'] = (
        scope: 'quark\u0000ada',
        encoded: '[{"id": "one"}]',
      );

      final cache = launch();
      await cache.hydrate();
      await pumpEventQueue();

      expect(cache.albums, isNull);
      expect(store.snapshots, isEmpty);
    });

    test('with nobody signed in nothing is written', () async {
      diskScope = null;
      launch().putAlbums([_album(1)]);
      await pumpEventQueue();

      expect(store.snapshots, isEmpty);
    });
  });
}
