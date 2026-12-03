import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/duplicates_controller.dart';
import 'package:quark/models/duplicate_group.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/duplicates_config.dart';
import 'package:quark/utils/error_text.dart';

StorageDevice _device(String serial, String name) => StorageDevice(
  name: name,
  devicePath: '/dev/$serial',
  mountPoint: '/mnt/$serial',
  fileSystem: 'ext4',
  totalBytes: 1,
  usedBytes: 0,
  availableBytes: 1,
  isInternal: false,
  isEnabled: true,
  serial: serial,
);

/// A Quark with one identical group spanning a USB drive and one similar
/// group, recording every delete.
class _FakeQuark {
  List<DuplicateGroup> groups = const [
    DuplicateGroup(
      isExact: true,
      photos: [
        DuplicateCopy(deviceSerial: '', relPath: 'Camera/beach.jpg'),
        DuplicateCopy(deviceSerial: 'USB1', relPath: 'Backups/beach.jpg'),
        DuplicateCopy(deviceSerial: '', relPath: 'beach copy.jpg'),
      ],
    ),
    DuplicateGroup(
      isExact: false,
      photos: [
        DuplicateCopy(deviceSerial: '', relPath: 'Camera/dog.jpg'),
        DuplicateCopy(deviceSerial: '', relPath: 'Edits/dog.jpg'),
      ],
    ),
  ];
  Object? loadError;
  final Set<String> failingDeletes = {};
  final List<String> calls = [];

  DuplicatesController controller() => DuplicatesController(
    getDuplicates: () async {
      calls.add('load');
      final error = loadError;
      if (error != null) throw error;
      return groups;
    },
    listDevices: () async => [_device('USB1', 'Backup drive')],
    mergeDuplicate: ({required keep, required delete}) async {
      if (failingDeletes.contains(delete.relPath)) {
        throw const ApiException(500);
      }
      calls.add(
        'merge(${delete.deviceSerial}:${delete.relPath} '
        'into ${keep.deviceSerial}:${keep.relPath})',
      );
    },
    thumbnailUrl: (path, {serial, size}) =>
        Uri.parse('https://quark.local/thumb?path=$path&serial=$serial'),
  );
}

void main() {
  test('names every copy by folder, and drive when not internal', () async {
    final controller = _FakeQuark().controller();

    await controller.load();

    final exact = controller.groups.first;
    expect(exact.isExact, isTrue);
    expect(exact.photos.map((p) => p.location), [
      'Camera',
      'Backup drive · Backups',
      'Files',
    ]);
    expect(controller.groups.last.isExact, isFalse);
    expect(
      controller.thumbnailUrl('USB1:Backups/beach.jpg').toString(),
      contains('serial=USB1'),
    );
  });

  test('never shows a home\'s storage path (#2575)', () async {
    final quark = _FakeQuark()
      ..groups = const [
        DuplicateGroup(
          isExact: true,
          photos: [
            DuplicateCopy(
              deviceSerial: '',
              relPath: 'users/ux-test/photos/dup-copy-1.jpg',
            ),
            DuplicateCopy(
              deviceSerial: '',
              relPath: 'users/ux-test/photos/2024/dup.jpg',
            ),
          ],
        ),
      ];
    final controller = quark.controller();

    await controller.load();

    expect(controller.groups.single.photos.map((p) => p.location), [
      'Photos',
      'Photos › 2024',
    ]);
  });

  test(
    'opens with nothing marked, then counts only what the user marks',
    () async {
      final controller = _FakeQuark().controller();

      await controller.load();

      expect(controller.selectedIds, isEmpty);
      expect(controller.hasSuggestions, isTrue);

      controller.toggle('USB1:Backups/beach.jpg');
      controller.toggle(':beach copy.jpg');

      final visible = {
        for (final group in controller.groups)
          for (final photo in group.photos) photo.id,
      };
      expect(controller.selectedIds, {
        'USB1:Backups/beach.jpg',
        ':beach copy.jpg',
      });
      expect(visible, containsAll(controller.selectedIds));
      expect(
        controller.selectedIds.length,
        2,
        reason: 'the count is the marked copies, not the groups on screen',
      );
    },
  );

  test('select suggested marks the spare identical copies and no similar '
      'ones', () async {
    final controller = _FakeQuark().controller();
    await controller.load();

    controller.selectSuggested();

    expect(controller.selectedIds, {
      'USB1:Backups/beach.jpg',
      ':beach copy.jpg',
    });
    expect(controller.hasSuggestions, isFalse);
  });

  test('select suggested keeps a copy the user left unmarked', () async {
    final controller = _FakeQuark().controller();
    await controller.load();
    controller.toggle(':Camera/beach.jpg');

    controller.selectSuggested();

    expect(controller.selectedIds, {':Camera/beach.jpg', ':beach copy.jpg'});
  });

  test('clears every mark', () async {
    final controller = _FakeQuark().controller();
    await controller.load();
    controller.selectSuggested();
    controller.toggle(':Edits/dog.jpg');

    controller.clearSelection();

    expect(controller.selectedIds, isEmpty);
  });

  test('lists the marked copies in the order the page shows them', () async {
    final controller = _FakeQuark().controller();
    await controller.load();

    controller.toggle(':Edits/dog.jpg');
    controller.toggle(':beach copy.jpg');

    expect(controller.selectedPhotos.map((p) => p.id), [
      ':beach copy.jpg',
      ':Edits/dog.jpg',
    ]);
  });

  test('hands each copy\'s path and drive to its thumbnail', () async {
    final controller = _FakeQuark().controller();
    await controller.load();

    expect(controller.thumbnailSource('USB1:Backups/beach.jpg'), (
      path: 'Backups/beach.jpg',
      serial: 'USB1',
    ));
    expect(controller.thumbnailSource(':Camera/dog.jpg'), (
      path: 'Camera/dog.jpg',
      serial: '',
    ));
    expect(controller.thumbnailSource('nope'), isNull);
  });

  test('a group always keeps one copy', () async {
    final controller = _FakeQuark().controller();
    await controller.load();

    controller.toggle(':Camera/beach.jpg');
    controller.toggle('USB1:Backups/beach.jpg');
    controller.toggle(':beach copy.jpg');
    expect(controller.selectedIds, isNot(contains(':beach copy.jpg')));
    expect(controller.selectedIds, {
      ':Camera/beach.jpg',
      'USB1:Backups/beach.jpg',
    });

    controller.toggle(':Camera/beach.jpg');
    controller.toggle(':beach copy.jpg');
    expect(controller.selectedIds, contains(':beach copy.jpg'));
    expect(controller.selectedIds, isNot(contains(':Camera/beach.jpg')));
  });

  test('a reload keeps the marks the user changed', () async {
    final controller = _FakeQuark().controller();
    await controller.load();

    controller.toggle(':beach copy.jpg');
    controller.toggle(':Edits/dog.jpg');
    await controller.load();

    expect(controller.selectedIds, {':beach copy.jpg', ':Edits/dog.jpg'});
  });

  test('a reload leaves a new group unmarked', () async {
    final quark = _FakeQuark();
    final controller = quark.controller();
    await controller.load();
    controller.toggle(':beach copy.jpg');

    quark.groups = [
      ...quark.groups,
      const DuplicateGroup(
        isExact: true,
        photos: [
          DuplicateCopy(deviceSerial: '', relPath: 'Camera/cat.jpg'),
          DuplicateCopy(deviceSerial: '', relPath: 'cat copy.jpg'),
        ],
      ),
    ];
    await controller.load();

    expect(controller.selectedIds, {':beach copy.jpg'});
  });

  test('a reload still keeps one copy of every group', () async {
    final quark = _FakeQuark();
    final controller = quark.controller();
    await controller.load();
    controller.toggle('USB1:Backups/beach.jpg');
    controller.toggle(':beach copy.jpg');

    quark.groups = [
      const DuplicateGroup(
        isExact: true,
        photos: [
          DuplicateCopy(deviceSerial: 'USB1', relPath: 'Backups/beach.jpg'),
          DuplicateCopy(deviceSerial: '', relPath: 'beach copy.jpg'),
        ],
      ),
    ];
    await controller.load();

    expect(controller.selectedIds, {':beach copy.jpg'});
  });

  /// The fake's groups plus one picture saved as a HEIC and a JPEG.
  List<DuplicateGroup> withFormats(_FakeQuark quark) => [
    ...quark.groups,
    const DuplicateGroup(
      isExact: false,
      maxDistance: 1,
      photos: [
        DuplicateCopy(deviceSerial: '', relPath: 'Camera/IMG_1.HEIC'),
        DuplicateCopy(deviceSerial: '', relPath: 'Export/IMG_1.jpg'),
      ],
    ),
  ];

  test(
    'a renamed export close enough to the original is the same picture',
    () async {
      final quark = _FakeQuark()
        ..groups = const [
          DuplicateGroup(
            isExact: false,
            maxDistance: 1,
            photos: [
              DuplicateCopy(deviceSerial: '', relPath: 'Camera/IMG_1.HEIC'),
              DuplicateCopy(deviceSerial: '', relPath: 'Export/Beach day.jpg'),
            ],
          ),
        ];
      final controller = quark.controller();

      await controller.load();

      expect(controller.formats, ['HEIC', 'JPEG']);
    },
  );

  test('two shots sharing a name in different formats are not', () async {
    final quark = _FakeQuark()
      ..groups = [
        for (final distance in [
          DuplicatesConfig.samePictureMaxDistance + 1,
          null,
        ])
          DuplicateGroup(
            isExact: false,
            maxDistance: distance,
            photos: const [
              DuplicateCopy(deviceSerial: '', relPath: 'Camera/IMG_1.HEIC'),
              DuplicateCopy(deviceSerial: '', relPath: 'Export/IMG_1.jpg'),
            ],
          ),
      ];
    final controller = quark.controller();

    await controller.load();

    expect(controller.formats, isEmpty);
  });

  test('offers the formats of a picture saved in several', () async {
    final quark = _FakeQuark();
    final controller = quark.controller();
    await controller.load();
    expect(controller.formats, isEmpty);

    quark.groups = withFormats(quark);
    await controller.load();

    expect(controller.formats, ['HEIC', 'JPEG']);
  });

  test('a preferred format marks the other copy of the same picture', () async {
    final quark = _FakeQuark();
    quark.groups = withFormats(quark);
    final controller = quark.controller();
    await controller.load();

    controller.setPreferredFormat('HEIC');
    expect(controller.selectedIds, {':Export/IMG_1.jpg'});

    controller.setPreferredFormat('JPEG');
    expect(controller.selectedIds, {':Camera/IMG_1.HEIC'});

    controller.setPreferredFormat(null);
    expect(controller.selectedIds, isEmpty);
  });

  test(
    'a preferred format leaves identical and similar groups alone',
    () async {
      final quark = _FakeQuark();
      quark.groups = withFormats(quark);
      final controller = quark.controller();
      await controller.load();
      controller.toggle(':beach copy.jpg');
      controller.toggle(':Edits/dog.jpg');

      controller.setPreferredFormat('HEIC');

      expect(controller.selectedIds, {
        ':beach copy.jpg',
        ':Edits/dog.jpg',
        ':Export/IMG_1.jpg',
      });
    },
  );

  test('a preferred format survives a reload and reaches new groups', () async {
    final quark = _FakeQuark();
    quark.groups = withFormats(quark);
    final controller = quark.controller();
    await controller.load();
    controller.setPreferredFormat('HEIC');

    quark.groups = [
      ...quark.groups,
      const DuplicateGroup(
        isExact: false,
        maxDistance: 2,
        photos: [
          DuplicateCopy(deviceSerial: '', relPath: 'Camera/IMG_2.heic'),
          DuplicateCopy(deviceSerial: '', relPath: 'Export/IMG_2.jpeg'),
        ],
      ),
    ];
    await controller.load();

    expect(controller.preferredFormat, 'HEIC');
    expect(controller.selectedIds, {':Export/IMG_1.jpg', ':Export/IMG_2.jpeg'});
  });

  test('a toggle after the preference wins until it changes', () async {
    final quark = _FakeQuark();
    quark.groups = withFormats(quark);
    final controller = quark.controller();
    await controller.load();
    controller.setPreferredFormat('HEIC');

    controller.toggle(':Export/IMG_1.jpg');
    await controller.load();
    expect(controller.selectedIds, isNot(contains(':Export/IMG_1.jpg')));

    controller.setPreferredFormat('JPEG');
    expect(controller.selectedIds, contains(':Camera/IMG_1.HEIC'));
  });

  test(
    'merges each marked copy into the first kept one, then reloads',
    () async {
      final quark = _FakeQuark();
      final controller = quark.controller();
      await controller.load();
      controller.toggle('USB1:Backups/beach.jpg');
      controller.toggle(':beach copy.jpg');
      quark.calls.clear();

      final failed = await controller.deleteSelected();

      expect(failed, 0);
      expect(quark.calls, [
        'merge(USB1:Backups/beach.jpg into :Camera/beach.jpg)',
        'merge(:beach copy.jpg into :Camera/beach.jpg)',
        'load',
      ]);
      expect(controller.isDeleting, isFalse);
    },
  );

  test('counts the copies it could not delete', () async {
    final quark = _FakeQuark()..failingDeletes.add('beach copy.jpg');
    final controller = quark.controller();
    await controller.load();
    controller.toggle(':beach copy.jpg');

    expect(await controller.deleteSelected(), 1);
  });

  test('keeps a failed load for the page to word', () async {
    final quark = _FakeQuark()..loadError = const ApiException(500);
    final controller = quark.controller();

    await controller.load();

    expect(controller.error, isA<ApiException>());
    expect(controller.groups, isEmpty);
    expect(controller.isLoading, isFalse);
  });

  group('carry summary', () {
    DuplicatesController summaryController(List<DuplicateCopy> copies) =>
        DuplicatesController(
          getDuplicates: () async => [
            DuplicateGroup(isExact: true, photos: copies),
          ],
          listDevices: () async => const [],
          mergeDuplicate: ({required keep, required delete}) async {},
          thumbnailUrl: (path, {serial, size}) => Uri.parse('memory:$path'),
        );

    test('names what moves to the copy kept', () async {
      final controller = summaryController(const [
        DuplicateCopy(deviceSerial: '', relPath: 'Camera/IMG_1.jpg'),
        DuplicateCopy(
          deviceSerial: '',
          relPath: 'Export/IMG_1.jpg',
          favorite: true,
          albumIds: [1, 2],
        ),
      ]);
      await controller.load();
      expect(controller.carrySummary, isEmpty);

      controller.toggle(':Export/IMG_1.jpg');

      expect(controller.carrySummary, [
        '2 album memberships and a favorite move to IMG_1.jpg.',
      ]);
    });

    test('leaves out what the kept copy already has', () async {
      final controller = summaryController(const [
        DuplicateCopy(
          deviceSerial: '',
          relPath: 'Camera/a.jpg',
          favorite: true,
          albumIds: [1],
        ),
        DuplicateCopy(
          deviceSerial: '',
          relPath: 'b.jpg',
          favorite: true,
          albumIds: [1, 2],
        ),
        DuplicateCopy(deviceSerial: '', relPath: 'c.jpg', albumIds: [2]),
      ]);
      await controller.load();
      controller
        ..toggle(':b.jpg')
        ..toggle(':c.jpg');

      expect(controller.carrySummary, ['An album membership moves to a.jpg.']);
    });

    test('carries onto the first copy left unmarked', () async {
      final controller = summaryController(const [
        DuplicateCopy(deviceSerial: '', relPath: 'a.jpg', favorite: true),
        DuplicateCopy(deviceSerial: '', relPath: 'b.jpg'),
        DuplicateCopy(deviceSerial: '', relPath: 'c.jpg'),
      ]);
      await controller.load();
      controller.toggle(':a.jpg');

      expect(controller.carrySummary, ['A favorite moves to b.jpg.']);
    });
  });
}
