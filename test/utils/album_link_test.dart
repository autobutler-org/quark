import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/utils/album_link.dart';

PhotoAlbum _album(
  int id,
  String name, {
  String? smartType,
  List<PhotoAlbum> children = const [],
}) => PhotoAlbum(
  id: id,
  name: name,
  smartType: smartType,
  createdAt: DateTime(2024),
  updatedAt: DateTime(2024),
  itemCount: 0,
  children: children,
);

void main() {
  final tree = [
    _album(1, 'Favorites', smartType: 'favorites'),
    _album(2, 'Trips', children: [_album(3, 'Japan'), _album(4, 'Iceland')]),
    _album(5, 'Summer Trip'),
    _album(6, 'Pets'),
    _album(7, 'Pets'),
    _album(8, 'a/b'),
    _album(9, '2024'),
    _album(2024, 'Twenty twenty-four'),
  ];

  int? resolve(String value) => resolveAlbumLink(tree, value)?.id;

  test('albumLink formats names, paths and id fallbacks and round-trips', () {
    for (final (id, expected) in [
      (1, 'Favorites'),
      (2, 'Trips'),
      (3, 'Trips/Japan'),
      (5, 'Summer Trip'),
      (6, '6'),
      (7, '7'),
      (8, '8'),
      (9, '2024'),
      (42, '42'),
    ]) {
      expect(albumLink(tree, id), expected, reason: 'album $id');
    }
    for (final id in [1, 2, 3, 4, 5, 6, 7, 8, 9]) {
      expect(resolve(albumLink(tree, id)), id, reason: 'round-trip $id');
    }
  });

  test('resolveAlbumLink resolves names, paths, case and ids', () {
    for (final (value, expected) in [
      ('Trips', 2),
      ('Trips/Japan', 3),
      ('Summer Trip', 5),
      ('Favorites', 1),
      ('trips/JAPAN', 3),
      ('favorites', 1),
      ('Pets', null),
      ('2024', 9),
      ('3', 3),
      ('6', 6),
      ('Nowhere', null),
      ('Trips/Nowhere', null),
      ('42', null),
      ('', null),
    ]) {
      expect(resolve(value), expected, reason: value);
    }
    expect(resolveAlbumLink([_album(-2, 'Demo')], '-2')?.id, -2);
    final mixed = [_album(1, 'trips'), _album(2, 'Trips')];
    expect(resolveAlbumLink(mixed, 'Trips')?.id, 2);
    expect(resolveAlbumLink(mixed, 'TRIPS'), isNull, reason: 'ambiguous');
  });
}
