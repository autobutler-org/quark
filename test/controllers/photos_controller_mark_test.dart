import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_visibility.dart';
import 'package:quark/services/private_photo_purge.dart';
import 'package:quark/utils/error_text.dart';

/// #4487: archiving the selection or moving it to private takes it out of
/// the grid and the kept list at once; only private purges the caches.
void main() {
  const a = wire.PhotoItem(
    relPath: 'camera/a.jpg',
    fileName: 'a.jpg',
    size: 1,
    mtime: 1700000000,
    serial: 'sd1',
  );
  const b = wire.PhotoItem(
    relPath: 'camera/b.jpg',
    fileName: 'b.jpg',
    size: 1,
    mtime: 1700000001,
    serial: '',
  );

  late List<wire.PhotoItem> library;
  late List<({PhotoMark mark, bool marked, List<String> paths})> marks;
  late List<List<PurgedPhoto>> purges;
  late PhotosListCache listCache;
  late AlbumsCache albumsCache;
  Object? markError;

  PhotosController controller() => PhotosController(
    isWeb: true,
    countDevices: false,
    activeHost: () => 'quark.local',
    listCache: listCache,
    albumsCache: albumsCache,
    listAlbums: ({bool tree = false}) async => [],
    listFavoriteKeys: () async => <String>{},
    getPhotos:
        ({
          int offset = 0,
          int limit = 50,
          String? serial,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => wire.PaginatedPhotosResponse(
          photos: offset == 0 ? library : const [],
          total: library.length,
          offset: offset,
          limit: limit,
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
    markPhotos: (mark, {required marked, required photos}) async {
      final error = markError;
      if (error != null) throw error;
      marks.add((
        mark: mark,
        marked: marked,
        paths: [for (final p in photos) '${p.serial}:${p.relPath}'],
      ));
      // The Quark leaves a marked photo out of the library from now on.
      final gone = {for (final p in photos) '${p.serial}:${p.relPath}'};
      library = [
        for (final item in library)
          if (!gone.contains('${item.serial}:${item.relPath}')) item,
      ];
    },
    purgePhotos: (photos) async => purges.add(photos.toList()),
  );

  setUp(() {
    library = const [a, b];
    marks = [];
    purges = [];
    markError = null;
    listCache = PhotosListCache(scope: () => 'test');
    albumsCache = AlbumsCache(scope: () => 'test');
  });

  test(
    'archiving the selection marks it, drops it, and purges nothing',
    () async {
      final c = controller();
      await c.refresh();
      c.enterSelectionMode();
      c.toggleSelection('sd1:camera/a.jpg');

      final outcome = await c.markSelected(PhotoMark.archived);

      expect(outcome.done, 1);
      expect(outcome.failed, 0);
      expect(marks.single.mark, PhotoMark.archived);
      expect(marks.single.marked, isTrue);
      expect(marks.single.paths, ['sd1:camera/a.jpg']);
      expect(purges, isEmpty);
      expect(c.photos.map((p) => p.id), [':camera/b.jpg']);
      expect(c.selectionMode, isFalse);
      expect(
        listCache
            .photos(sort: c.sortField, order: c.sortOrder)!
            .photos
            .map((p) => p.fileName),
        ['b.jpg'],
      );
    },
  );

  test('moving the selection to private purges every copy of it', () async {
    final now = DateTime.utc(2026);
    albumsCache
      ..putAlbums([
        PhotoAlbum(
          id: 7,
          name: 'Trip',
          createdAt: now,
          updatedAt: now,
          itemCount: 2,
        ),
      ])
      ..putItems(
        7,
        [
          PhotoAlbumItem(
            id: 1,
            albumId: 7,
            deviceSerial: 'sd1',
            relPath: 'camera/a.jpg',
            addedAt: now,
          ),
        ],
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      );
    final c = controller();
    await c.refresh();
    // Refresh repopulates albumsCache.albums from listAlbums; seed it again
    // right before markSelected to assert dropAlbums() clears it.
    albumsCache.putAlbums([
      PhotoAlbum(
        id: 7,
        name: 'Trip',
        createdAt: now,
        updatedAt: now,
        itemCount: 2,
      ),
    ]);
    c.enterSelectionMode();
    c.toggleSelection('sd1:camera/a.jpg');
    c.toggleSelection(':camera/b.jpg');

    final outcome = await c.markSelected(PhotoMark.private);

    expect(outcome.done, 2);
    expect(marks.single.mark, PhotoMark.private);
    expect(purges.single.map((p) => (p.serial, p.relPath, p.version)), [
      ('sd1', 'camera/a.jpg', '1700000000.0'),
      ('', 'camera/b.jpg', '1700000001.0'),
    ]);
    expect(c.photos, isEmpty);
    expect(
      albumsCache.items(
        7,
        sort: PhotoSortField.added,
        order: PhotoSortOrder.desc,
      ),
      isNull,
    );
    expect(albumsCache.albums, isEmpty);
  });

  test('a refused mark keeps the photos and their selection', () async {
    markError = const ApiException(404);
    final c = controller();
    await c.refresh();
    c.enterSelectionMode();
    c.toggleSelection('sd1:camera/a.jpg');

    final outcome = await c.markSelected(PhotoMark.private);

    expect(outcome.failed, 1);
    expect(outcome.error, isA<ApiException>());
    expect(purges, isEmpty);
    expect(c.photos, hasLength(2));
    expect(c.selectedIds, {'sd1:camera/a.jpg'});
  });
}
