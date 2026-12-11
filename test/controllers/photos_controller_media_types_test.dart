import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_media_type_counts.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A Quark whose library holds a photo, a screenshot and a video, and which
/// lists one kind of media when asked for it (#4178).
class _Quark {
  static const kinds = {
    'beach.jpg': <PhotoMediaType>{},
    'Screenshot_1.png': {PhotoMediaType.screenshots},
    'clip.mp4': {PhotoMediaType.videos},
  };
  final List<PhotoFilter> asked = [];
  int countCalls = 0;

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
        }) async {
          asked.add(filter);
          final names = [
            for (final MapEntry(:key, :value) in kinds.entries)
              if (filter.kind == null || value.contains(filter.kind)) key,
          ];
          return wire.PaginatedPhotosResponse(
            photos: [
              for (final name in names)
                wire.PhotoItem(
                  relPath: name,
                  fileName: name,
                  size: 1,
                  mtime: 0,
                  serial: 'sd1',
                ),
            ],
            total: names.length,
            offset: 0,
            limit: limit,
          );
        },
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
          offset: 0,
          limit: limit,
        ),
    getMediaTypeCounts: () async {
      countCalls++;
      return const PhotoMediaTypeCounts(
        counts: {PhotoMediaType.screenshots: 1, PhotoMediaType.videos: 1},
        pending: 2,
      );
    },
    listFavoriteKeys: () async => {},
    listAlbums: ({bool tree = false}) async => const [],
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

  test('counts the media types on refresh', () async {
    final quark = _Quark();
    final c = quark.controller();
    expect(c.mediaTypeCounts.counts, isEmpty);

    await c.refresh();
    await pumpEventQueue();

    expect(quark.countCalls, 1);
    expect(c.mediaTypeCounts.counts[PhotoMediaType.screenshots], 1);
    expect(c.mediaTypeCounts.pending, 2);
  });

  test('a media type view lists the library through kind=', () async {
    final quark = _Quark();
    final c = quark.controller();
    await c.refresh();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    await c.showMediaType(PhotoMediaType.screenshots);

    expect(c.mediaType, PhotoMediaType.screenshots);
    expect(c.smartAlbum, isNull);
    expect(quark.asked.last.queryParameters['kind'], 'screenshots');
    expect(_names(c), ['Screenshot_1.png']);

    await c.showMediaType(null);

    expect(c.mediaType, isNull);
    expect(quark.asked.last.queryParameters.containsKey('kind'), isFalse);
    expect(_names(c), ['beach.jpg', 'Screenshot_1.png', 'clip.mp4']);
  });

  test('a tag filter keeps the view it narrows', () async {
    final quark = _Quark();
    final c = quark.controller();
    await c.refresh();
    await c.showMediaType(PhotoMediaType.videos);

    await c.setFilter(c.filter.copyWith(favorites: true));

    expect(c.mediaType, PhotoMediaType.videos);
    expect(quark.asked.last.favorites, isTrue);
    expect(quark.asked.last.kind, PhotoMediaType.videos);
  });
}
