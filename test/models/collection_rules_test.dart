import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_folders.dart';

void main() {
  test('rules round-trip as the Quark sends and takes them (#3570)', () {
    final json = {
      'match': 'any',
      'dates': {'field': 'added', 'from': '2024-07-01', 'to': '2024-07-31'},
      'folders': [
        {'serial': 'USB1', 'path': 'DCIM'},
      ],
      'folderNames': ['Screenshots'],
      'favorites': true,
      'fileTypes': ['png'],
      'namePatterns': ['Screenshot*'],
    };
    final rules = CollectionRules.fromJson(json);
    expect(rules.matchAny, isTrue);
    expect(rules.dates!.added, isTrue);
    expect(rules.dates!.from, DateTime(2024, 7, 1));
    expect(rules.folders, [
      const PhotoFolderRule(serial: 'USB1', path: 'DCIM'),
    ]);
    expect(rules.toJson(), json);
  });

  test('an empty rule set leaves every key out', () {
    expect(const CollectionRules().toJson(), isEmpty);
    expect(CollectionRules.fromJson(const {}).matchAny, isFalse);
  });

  test('a preset collection is a collection, not a system album', () {
    final album = PhotoAlbum.fromJson({
      'id': 3,
      'name': 'Screenshots',
      'smartType': 'screenshots',
      'createdAt': '2026-01-01T00:00:00Z',
      'updatedAt': '2026-01-01T00:00:00Z',
      'rules': {
        'namePatterns': ['Screenshot*'],
      },
    });
    expect(album.isCollection, isTrue);
    expect(album.isSystemAlbum, isFalse);
    expect(album.fillsItself, isTrue);
  });

  test('an exclusion is keyed by its drive and path', () {
    final photo = CollectionExclusion.fromJson({
      'deviceSerial': 'USB1',
      'relPath': 'a/b.png',
    });
    expect(photo.id, 'USB1:a/b.png');
  });
}
