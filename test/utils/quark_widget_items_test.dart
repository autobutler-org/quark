import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/utils/quark_widget_items.dart';

PhotoAlbum _album(
  int id,
  String name, {
  int? parentId,
  String? smartType,
  CollectionRules? rules,
  List<PhotoAlbum> children = const [],
}) => PhotoAlbum(
  id: id,
  name: name,
  parentId: parentId,
  smartType: smartType,
  rules: rules,
  createdAt: DateTime.utc(2025, 1, 1),
  updatedAt: DateTime.utc(2025, 1, 1),
  itemCount: 0,
  children: children,
);

void main() {
  test(
    'toUserAlbumItems omits system albums and collections at every level',
    () {
      const rules = CollectionRules(favorites: true);
      final albums = [
        _album(1, 'Favorites', smartType: 'favorites'),
        _album(2, 'Screenshots', smartType: 'screenshots', rules: rules),
        _album(
          3,
          'Trips',
          children: [
            _album(4, 'Trip screenshots', parentId: 3, rules: rules),
            _album(
              5,
              'Italy',
              parentId: 3,
              children: [
                _album(6, 'Rome PNGs', parentId: 5, rules: rules),
                _album(7, 'Florence', parentId: 5),
              ],
            ),
          ],
        ),
      ];

      final pickerItems = albums.toUserAlbumItems();
      expect(pickerItems.map((a) => a.id), [3]);
      expect(pickerItems.single.children.map((a) => a.id), [5]);
      expect(pickerItems.single.children.single.children.map((a) => a.id), [7]);
    },
  );

  test('an ordinary album carries its cover; others keep their glyph '
      '(#4194)', () {
    PhotoAlbum withCover(int id, {String? smartType, CollectionRules? rules}) =>
        PhotoAlbum.fromJson({
          'id': id,
          'name': 'Album $id',
          'parentId': null,
          'smartType': ?smartType,
          if (rules != null) 'rules': rules.toJson(),
          'createdAt': '2025-01-01T00:00:00Z',
          'updatedAt': '2025-01-01T00:00:00Z',
          'itemCount': 2,
          'cover': {'deviceSerial': 'sd1', 'relPath': 'trips/a.jpg'},
        });

    final trips = withCover(1);
    expect(trips.cover, (deviceSerial: 'sd1', relPath: 'trips/a.jpg'));
    expect(trips.toAlbumItem().coverId, 'sd1:trips/a.jpg');
    expect(withCover(2, smartType: 'favorites').toAlbumItem().coverId, isNull);
    expect(
      withCover(
        3,
        rules: const CollectionRules(favorites: true),
      ).toAlbumItem().coverId,
      isNull,
    );
    expect(_album(4, 'Empty').cover, isNull);
  });

  test('a photo filter becomes the filter bar\'s chips (#3567)', () {
    const filter = PhotoFilter(favorites: true, tagIds: [2, 9, 1], q: 'x');
    const tags = [
      PhotoTag(id: 1, name: 'beach'),
      PhotoTag(id: 2, name: 'school'),
    ];

    final items = filter.items(tags);

    expect(items.map((item) => item.id), ['favorites', 'tag:2', 'tag:1']);
    expect(items.map((item) => item.label), ['Favorites', 'school', 'beach']);
    expect(PhotoFilter.none.items(tags), isEmpty);
  });
}
