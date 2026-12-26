import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMediaType;

/// The photo listing filter (#3567): which query parameters it sends, and
/// how a tag is added and dropped.
void main() {
  test('no filter sends no parameters', () {
    expect(PhotoFilter.none.isEmpty, isTrue);
    expect(PhotoFilter.none.queryParameters, isEmpty);
    expect(const PhotoFilter(q: '  ').isEmpty, isTrue);
  });

  test('sends favorite, one tag per id, and a trimmed q', () {
    const filter = PhotoFilter(favorites: true, tagIds: [3, 1], q: ' beach ');

    expect(filter.isEmpty, isFalse);
    expect(filter.queryParameters, {
      'favorite': 'true',
      'tag': ['3', '1'],
      'q': 'beach',
    });
    expect(
      Uri(
        path: '$apiBasePath/photos',
        queryParameters: filter.queryParameters,
      ).query,
      'favorite=true&tag=3&tag=1&q=beach',
    );
  });

  test('adds a tag once and drops it again', () {
    final filter = PhotoFilter.none.withTag(3).withTag(1).withTag(3);

    expect(filter.tagIds, [3, 1]);
    expect(filter.withoutTag(3).tagIds, [1]);
    expect(filter.withoutTag(1).withoutTag(3), PhotoFilter.none);
  });

  test('asks for the shared library alone (#4181)', () {
    const shared = PhotoFilter(shared: true);

    expect(shared.isEmpty, isFalse);
    expect(shared.queryParameters, {'under': 'shared'});
    expect(shared == PhotoFilter.none, isFalse);
    // Narrowing further, and dropping that, both stay in the library.
    expect(shared.copyWith(q: 'x').queryParameters['under'], 'shared');
    expect(
      shared.withKind(PhotoMediaType.videos).queryParameters['under'],
      'shared',
    );
    expect(shared.withTag(3).withoutNarrowing, shared);
  });

  test('two filters with the same fields are equal', () {
    expect(
      const PhotoFilter(favorites: true, tagIds: [1]),
      PhotoFilter.none.copyWith(favorites: true, tagIds: [1]),
    );
    expect(
      const PhotoFilter(tagIds: [1]).hashCode,
      PhotoFilter(tagIds: [1]).hashCode,
    );
  });

  test('clears one filter bar chip by its id', () {
    const filter = PhotoFilter(favorites: true, tagIds: [3, 1], q: 'x');

    expect(
      filter.withoutItem(PhotoFilter.favoritesItemId),
      const PhotoFilter(tagIds: [3, 1], q: 'x'),
    );
    expect(
      filter.withoutItem(PhotoFilter.tagItemId(3)),
      const PhotoFilter(favorites: true, tagIds: [1], q: 'x'),
    );
    expect(filter.withoutItem('camera:7'), filter);
    expect(filter.withoutNarrowing, const PhotoFilter(q: 'x'));
  });

  test('drops a removed tag and keeps the rest', () {
    const filter = PhotoFilter(favorites: true, tagIds: [3, 1]);

    expect(identical(filter.keepingTags([1, 2, 3]), filter), isTrue);
    expect(
      filter.keepingTags([1, 2]),
      const PhotoFilter(favorites: true, tagIds: [1]),
    );
  });

  test('asks for one kind of media, and keeps it through the filter bar', () {
    const filter = PhotoFilter(
      favorites: true,
      q: 'x',
      kind: PhotoMediaType.slowMotion,
    );

    expect(filter.queryParameters['kind'], 'slow-motion');
    expect(filter.isEmpty, isFalse);
    expect(const PhotoFilter(kind: PhotoMediaType.raw).isEmpty, isFalse);
    expect(filter.copyWith(favorites: false).kind, PhotoMediaType.slowMotion);
    expect(
      filter.withoutNarrowing,
      const PhotoFilter(q: 'x', kind: PhotoMediaType.slowMotion),
    );
    expect(filter.withKind(null).queryParameters.containsKey('kind'), isFalse);
    expect(filter == filter.withKind(PhotoMediaType.raw), isFalse);
  });
}
