import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

wire.PhotoItem _photo(String name) => wire.PhotoItem(
  relPath: 'camera/$name',
  fileName: name,
  size: 1,
  mtime: 0,
  serial: 'sd1',
);

wire.PaginatedPhotosResponse _page(List<String> names, int offset, int limit) {
  final start = offset.clamp(0, names.length);
  final end = (start + limit).clamp(start, names.length);
  return wire.PaginatedPhotosResponse(
    photos: [for (final name in names.sublist(start, end)) _photo(name)],
    total: names.length,
    offset: start,
    limit: limit,
  );
}

/// A Quark whose library is [library] and whose last 30 days are [recent],
/// recording what Recently added is asked for.
class _Quark {
  List<String> library = ['old.jpg', 'new.jpg'];
  List<String> recent = ['new.jpg'];
  Object? recentError;
  final List<String> recentCalls = [];
  PhotoSortField? recentSort;

  PhotosController controller() => PhotosController(
    isWeb: true,
    countDevices: false,
    searchFiles: null,
    listCache: PhotosListCache(scope: () => 'a'),
    albumsCache: AlbumsCache(scope: () => 'a'),
    activeHost: () => 'https://quark.local',
    getPhotos:
        ({
          int offset = 0,
          int limit = 50,
          String? serial,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => _page(library, offset, limit),
    getRecentPhotos:
        ({
          int offset = 0,
          int limit = 50,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          final query = filter.q.trim();
          recentCalls.add(
            query.isEmpty ? 'recent($offset)' : 'recent($offset, q: $query)',
          );
          recentSort = sort;
          final error = recentError;
          if (error != null) throw error;
          final filtered = query.isEmpty
              ? recent
              : [
                  for (final name in recent)
                    if (name.toLowerCase().contains(query.toLowerCase())) name,
                ];
          return _page(filtered, offset, limit);
        },
    listFavoriteKeys: () async => {},
    listAlbums: ({bool tree = false}) async => [
      PhotoAlbum(
        id: 1,
        name: 'Trips',
        createdAt: DateTime(2024),
        updatedAt: DateTime(2024),
        itemCount: 1,
      ),
    ],
    listAlbumItems:
        (
          albumId, {
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async => const [],
  );
}

List<String> _names(PhotosController c) => [
  for (final photo in c.photos) photo.name,
];

void main() {
  setUp(() {
    AppSettings.instance.photoSortField.value = PhotoSortField.added;
    AppSettings.instance.photoSortOrder.value = PhotoSortOrder.desc;
  });

  test('counts Recently added on every refresh, whatever shows', () async {
    final quark = _Quark();
    final c = quark.controller();
    expect(c.recentlyAddedCount, isNull);

    await c.refresh();

    expect(c.recentlyAddedCount, 1);
    expect(c.smartAlbum, isNull);
    expect(_names(c), ['old.jpg', 'new.jpg']);
  });

  test('narrows the grid to the photos added recently, in its sort', () async {
    final quark = _Quark();
    final c = quark.controller();
    await c.refresh();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.smartAlbum, SmartAlbum.recentlyAdded);
    expect(c.selectedAlbumId, isNull);
    expect(_names(c), ['new.jpg']);
    expect(c.showsCategories, isFalse);

    await c.setSort(PhotoSortField.name, PhotoSortOrder.asc);
    expect(quark.recentSort, PhotoSortField.name);
  });

  test('pages Recently added as the grid scrolls', () async {
    final quark = _Quark()..recent = [for (var i = 0; i < 70; i++) '$i.jpg'];
    final c = quark.controller();
    await c.refresh();
    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.photoCount, PhotosController.pageSize);
    expect(c.hasMore, isTrue);
    expect(c.photoTotal, 70);

    await c.loadMoreQuarkPhotos();

    expect(c.photoCount, 70);
    expect(c.hasMore, isFalse);
    expect(quark.recentCalls, ['recent(0)', 'recent(50)']);
  });

  test('opening it ends a selection and leaves the album showing', () async {
    final c = _Quark().controller();
    await c.refresh();
    await c.showAlbum(1);
    c.enterSelectionMode();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.selectedAlbumId, isNull);
    expect(c.selectionMode, isFalse);
    expect(c.albumLink, isNull);
  });

  test('an album, All photos or adding to an album leaves it', () async {
    final c = _Quark().controller();
    await c.refresh();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    await c.showAlbum(1);
    expect(c.smartAlbum, isNull);
    expect(c.selectedAlbumId, 1);

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    c.showSmartAlbum(null);
    expect(c.smartAlbum, isNull);
    expect(_names(c), ['old.jpg', 'new.jpg']);

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    c.enterSelectionMode(addingTo: const AlbumItem(id: 1, name: 'Trips'));
    expect(c.smartAlbum, isNull);
  });

  test('the URL moving to the library leaves it showing', () async {
    final c = _Quark().controller();
    await c.refresh();
    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    await c.showAlbumLink(null);

    expect(c.smartAlbum, SmartAlbum.recentlyAdded);
  });

  test('says why it could not be listed, and keeps what showed', () async {
    final quark = _Quark()..recentError = const ApiException(500);
    final c = quark.controller();
    await c.refresh();
    c.showSmartAlbum(SmartAlbum.recentlyAdded);

    expect(c.recentError, isA<ApiException>());
    expect(c.recentlyAddedCount, isNull);
    expect(c.photos, isEmpty);

    quark.recentError = null;
    await c.refresh();
    expect(c.recentError, isNull);
    expect(_names(c), ['new.jpg']);

    quark.recentError = const ApiException(500);
    await c.refresh();
    expect(_names(c), ['new.jpg']);
  });
}
