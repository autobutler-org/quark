import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_cleanup_controller.dart';
import 'package:quark/models/cleanup_queue.dart';

/// The cleanup review's controller (#3500): nothing marked until the user
/// marks it, a burst never gives up its last frame, frames merge into the
/// one kept, and the space moved is reported after the delete.
void main() {
  // A burst of three, one frame a favorite in album 7; a screenshot; a video.
  final json = {
    'bursts': [
      {
        'id': ':party/b1.jpg',
        'photos': [
          {'relPath': 'party/b1.jpg', 'fileName': 'b1.jpg', 'size': 100},
          {
            'relPath': 'party/b2.jpg',
            'fileName': 'b2.jpg',
            'size': 200,
            'favorite': true,
            'albumIds': [7],
          },
          {'relPath': 'party/b3.jpg', 'fileName': 'b3.jpg', 'size': 300},
        ],
      },
    ],
    'burstTotal': 1,
    'screenshots': [
      {
        'relPath': 'Screenshots/s.png',
        'fileName': 's.png',
        'size': 1000,
        'mtime': 1700000000,
      },
    ],
    'screenshotTotal': 40,
    'largeVideos': [
      {
        'deviceSerial': 'USB1',
        'relPath': 'Camera/big.mov',
        'fileName': 'big.mov',
        'size': 5000,
        'isVideo': true,
      },
    ],
    'largeVideoTotal': 1,
  };

  late List<String> calls;
  late Set<String> failing;
  late int loads;

  PhotoCleanupController controller() {
    calls = [];
    failing = {};
    loads = 0;
    return PhotoCleanupController(
      getQueue: () async {
        loads++;
        return CleanupQueue.fromJson(json);
      },
      listDevices: () async => const [],
      mergeDuplicate: ({required keep, required delete}) async {
        if (failing.contains(delete.relPath)) throw Exception('refused');
        calls.add('merge ${delete.relPath} into ${keep.relPath}');
      },
      deleteFile: (rootDir, fileName, {deviceSerial}) async {
        if (failing.contains('$rootDir/$fileName')) throw Exception('gone');
        calls.add('delete $rootDir/$fileName on ${deviceSerial ?? 'internal'}');
      },
      thumbnailUrl: (path, {serial, size}) =>
          Uri.parse('https://quark/thumb/$path'),
    );
  }

  test('loads the three sections with nothing marked', () async {
    final c = controller();
    await c.load();

    expect(c.bursts.single.frames.map((f) => f.name), [
      'b1.jpg',
      'b2.jpg',
      'b3.jpg',
    ]);
    expect(c.screenshots.single.name, 's.png');
    expect(c.screenshotTotal, 40);
    expect(c.largeVideos.single.isVideo, isTrue);
    expect(c.largeVideos.single.location, contains('USB1'));
    expect(c.selectedIds, isEmpty);
  });

  test('a burst always keeps one frame', () async {
    final c = controller();
    await c.load();

    c.toggle(':party/b1.jpg');
    c.toggle(':party/b2.jpg');
    c.toggle(':party/b3.jpg');
    expect(c.selectedIds, {':party/b1.jpg', ':party/b2.jpg'});

    c.toggle(':party/b1.jpg');
    c.toggle(':party/b3.jpg');
    expect(c.selectedIds, {':party/b2.jpg', ':party/b3.jpg'});
  });

  test('screenshots and videos mark freely and add up', () async {
    final c = controller();
    await c.load();

    c.toggle(':Screenshots/s.png');
    c.toggle('USB1:Camera/big.mov');
    expect(c.selectedBytes, 6000);
    c.clearSelection();
    expect(c.selectedIds, isEmpty);
  });

  test('says what the kept frame gains', () async {
    final c = controller();
    await c.load();

    c.toggle(':party/b2.jpg');
    expect(c.carrySummary, [
      'An album membership and a favorite move to b1.jpg.',
    ]);
  });

  test('deletes frames into the kept one and the rest as files, '
      'then reports what moved', () async {
    final c = controller();
    await c.load();
    c.toggle(':party/b1.jpg');
    c.toggle(':party/b3.jpg');
    c.toggle(':Screenshots/s.png');
    c.toggle('USB1:Camera/big.mov');

    final result = await c.deleteSelected();

    expect(calls, [
      'merge party/b1.jpg into party/b2.jpg',
      'merge party/b3.jpg into party/b2.jpg',
      'delete Screenshots/s.png on internal',
      'delete Camera/big.mov on USB1',
    ]);
    expect(result.failed, 0);
    expect(result.movedBytes, 100 + 300 + 1000 + 5000);
    expect(loads, 2);
  });

  test('a failed delete is counted, not reported as moved', () async {
    final c = controller();
    await c.load();
    c.toggle(':Screenshots/s.png');
    c.toggle('USB1:Camera/big.mov');
    failing.add('Camera/big.mov');

    final result = await c.deleteSelected();

    expect(result.failed, 1);
    expect(result.movedBytes, 1000);
    expect(c.selectedIds, {'USB1:Camera/big.mov'});
  });

  test('a load that fails is reported', () async {
    final c = PhotoCleanupController(
      getQueue: () async => throw Exception('down'),
      listDevices: () async => const [],
    );
    await c.load();
    expect(c.error, isNotNull);
    expect(c.isLoading, isFalse);
  });
}
