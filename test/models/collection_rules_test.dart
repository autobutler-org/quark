import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark_widgets/quark_widgets.dart';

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
      'tags': [4, 9],
      'dimensions': {
        'minWidth': 640,
        'maxHeight': 2532,
        'aspect': 0.49,
        'aspectTolerance': 0.15,
      },
    };
    final rules = CollectionRules.fromJson(json);
    expect(rules.matchAny, isTrue);
    expect(rules.dates!.added, isTrue);
    expect(rules.dates!.from, DateTime(2024, 7, 1));
    expect(rules.folders, [
      const PhotoFolderRule(serial: 'USB1', path: 'DCIM'),
    ]);
    expect(rules.tags, [4, 9]);
    expect(rules.dimensions!.minWidth, 640);
    expect(rules.dimensions!.maxWidth, isNull);
    expect(rules.dimensions!.aspect, 0.49);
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

  test(
    'a size rule reads 0 as no bound and drops a lone tolerance (#4540)',
    () {
      final rule = CollectionDimensionsRule.fromJson(const {
        'minWidth': 0,
        'maxWidth': 1170,
        'aspectTolerance': 0.1,
      });
      expect(rule.minWidth, isNull);
      expect(rule.aspect, isNull);
      expect(rule.toJson(), {'maxWidth': 1170});
    },
  );

  test('the rules form maps the size rule both ways (#4540)', () {
    const rules = CollectionRules(
      dimensions: CollectionDimensionsRule(
        minHeight: 1920,
        aspect: 0.49,
        aspectTolerance: 0.15,
      ),
    );
    final value = rules.toValue();
    expect(
      value.dimensions,
      const CollectionDimensions(
        minHeight: 1920,
        aspect: 0.49,
        aspectTolerance: 0.15,
      ),
    );
    expect(value.toRules().toJson(), rules.toJson());
    expect(const CollectionRules().toValue().toRules().dimensions, isNull);
  });

  test('keepingTags strips deleted ids and keeps other rules (#4541)', () {
    final rules = CollectionRules(
      matchAny: true,
      favorites: true,
      fileTypes: const ['png'],
      tags: const [1, 2, 3],
      dimensions: const CollectionDimensionsRule(minWidth: 10),
    );
    expect(identical(rules.keepingTags(const [1, 2, 3, 4]), rules), isTrue);

    final kept = rules.keepingTags(const [2, 4]);
    expect(kept.matchAny, isTrue);
    expect(kept.favorites, isTrue);
    expect(kept.fileTypes, ['png']);
    expect(kept.tags, [2]);
    expect(kept.dimensions!.minWidth, 10);
  });

  test('the arrival window round-trips, 0 for no limit (#978)', () {
    final month = CollectionRules.fromJson({
      'imported': {'days': 30},
    });
    expect(month.reviewDays, 30);
    expect(month.toJson(), {
      'imported': {'days': 30},
    });
    expect(month.toValue().reviewDays, 30);
    expect(month.toValue().withReviewDays(7).toRules().toJson(), {
      'imported': {'days': 7},
    });

    final forever = CollectionRules.fromJson({'imported': <String, dynamic>{}});
    expect(forever.reviewDays, 0);
    expect(forever.toJson(), {'imported': <String, dynamic>{}});
    expect(const CollectionRules().toJson().containsKey('imported'), isFalse);
    expect(
      const CollectionRules(
        reviewDays: 30,
        tags: [1],
      ).keepingTags(const []).reviewDays,
      30,
    );
  });

  test('only the todo smart type is To-Do (#978)', () {
    PhotoAlbum album(String? smartType) => PhotoAlbum(
      id: 1,
      name: 'x',
      smartType: smartType,
      rules: const CollectionRules(reviewDays: 30),
      createdAt: DateTime(2024),
      updatedAt: DateTime(2024),
      itemCount: 0,
    );
    expect(album('todo').isToDo, isTrue);
    expect(album('todo').toAlbumItem().isInbox, isTrue);
    expect(album('screenshots').isToDo, isFalse);
    expect(album('todo').isSystemAlbum, isFalse);
  });
}
