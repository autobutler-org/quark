import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_media_type_counts.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_photos_quark.dart';

/// Creates a fake Quark holding a photo, a screenshot and a video (#4178).
FakePhotosQuark _quark() => FakePhotosQuark(
  isWeb: true,
  countDevices: false,
  libraryDir: '',
  mediaKinds: const {
    'beach.jpg': <PhotoMediaType>{},
    'Screenshot_1.png': {PhotoMediaType.screenshots},
    'clip.mp4': {PhotoMediaType.videos},
  },
  mediaTypeCounts: const PhotoMediaTypeCounts(
    counts: {PhotoMediaType.screenshots: 1, PhotoMediaType.videos: 1},
    pending: 2,
  ),
  albums: const [],
);

void main() {
  setUp(() {
    AppSettings.instance.photoSortField.value = PhotoSortField.added;
    AppSettings.instance.photoSortOrder.value = PhotoSortOrder.desc;
  });

  test('counts the media types on refresh', () async {
    final quark = _quark();
    final c = quark.controller();
    expect(c.mediaTypeCounts.counts, isEmpty);

    await c.refresh();
    await pumpEventQueue();

    expect(quark.mediaTypeCountCalls, 1);
    expect(c.mediaTypeCounts.counts[PhotoMediaType.screenshots], 1);
    expect(c.mediaTypeCounts.pending, 2);
  });

  test('a media type view lists the library through kind=', () async {
    final quark = _quark();
    final c = quark.controller();
    await c.refresh();

    c.showSmartAlbum(SmartAlbum.recentlyAdded);
    await c.showMediaType(PhotoMediaType.screenshots);

    expect(c.mediaType, PhotoMediaType.screenshots);
    expect(c.smartAlbum, isNull);
    expect(
      quark.askedPhotosFilters.last.queryParameters['kind'],
      'screenshots',
    );
    expect(photoNames(c), ['Screenshot_1.png']);

    await c.showMediaType(null);

    expect(c.mediaType, isNull);
    expect(
      quark.askedPhotosFilters.last.queryParameters.containsKey('kind'),
      isFalse,
    );
    expect(photoNames(c), ['beach.jpg', 'Screenshot_1.png', 'clip.mp4']);
  });

  test('a tag filter keeps the view it narrows', () async {
    final quark = _quark();
    final c = quark.controller();
    await c.refresh();
    await c.showMediaType(PhotoMediaType.videos);

    await c.setFilter(c.filter.copyWith(favorites: true));

    expect(c.mediaType, PhotoMediaType.videos);
    expect(quark.askedPhotosFilters.last.favorites, isTrue);
    expect(quark.askedPhotosFilters.last.kind, PhotoMediaType.videos);
  });
}
