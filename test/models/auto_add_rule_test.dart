import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_folders.dart';

/// #3568: an album's auto-add rule as the Quark sends and takes it.
void main() {
  test('a rule writes only the parts that are set', () {
    expect(const AutoAddRule().toJson(), isEmpty);
    expect(
      AutoAddRule(
        from: DateTime(2024, 7, 1),
        folders: const [PhotoFolderRule(serial: 'USB1', path: 'DCIM')],
      ).toJson(),
      {
        'from': '2024-07-01',
        'folders': [
          {'serial': 'USB1', 'path': 'DCIM'},
        ],
      },
    );
  });

  test('a rule of tags alone writes and reads its tags (#4568)', () {
    const rule = AutoAddRule(tags: ['Garden', 'Summer']);
    expect(rule.toJson(), {
      'tags': ['Garden', 'Summer'],
    });
    expect(AutoAddRule.fromJson(rule.toJson()).tags, ['Garden', 'Summer']);
    expect(const AutoAddRule().toJson().containsKey('tags'), isFalse);
  });

  test('an album reads its rule, whether it is paused, and the items it '
      'added', () {
    final album = PhotoAlbum.fromJson({
      'id': 7,
      'name': 'Garden',
      'parentId': null,
      'autoAdd': {
        'to': '2024-12-31',
        'folders': [
          {'serial': '', 'path': 'DCIM/Garden'},
        ],
      },
      'autoAddPaused': true,
      'createdAt': '2024-07-01T00:00:00Z',
      'updatedAt': '2024-07-01T00:00:00Z',
      'itemCount': 2,
    });
    expect(album.autoAdd!.from, isNull);
    expect(album.autoAdd!.to, DateTime(2024, 12, 31));
    expect(album.autoAdd!.folders.single.path, 'DCIM/Garden');
    expect(album.autoAddPaused, isTrue);
    expect(album.isCollection, isFalse);

    final plain = PhotoAlbum.fromJson({
      'id': 8,
      'name': 'Trips',
      'createdAt': '2024-07-01T00:00:00Z',
      'updatedAt': '2024-07-01T00:00:00Z',
    });
    expect(plain.autoAdd, isNull);
    expect(plain.autoAddPaused, isFalse);

    final item = PhotoAlbumItem.fromJson({
      'id': 1,
      'albumId': 7,
      'deviceSerial': '',
      'relPath': 'DCIM/Garden/rose.jpg',
      'addedAt': '2024-07-05T00:00:00Z',
      'autoAdded': true,
    });
    expect(item.autoAdded, isTrue);
    expect(PhotoAlbumItem.fromJson(item.toJson()).autoAdded, isTrue);
  });
}
