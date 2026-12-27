import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_storage_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as api;
import 'package:quark/models/photo_storage_usage.dart';
import 'package:quark/services/storage_service.dart';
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

api.PhotoItem _photo(String relPath, int size, {String serial = ''}) =>
    api.PhotoItem(
      relPath: relPath,
      fileName: relPath.split('/').last,
      size: size,
      mtime: 1700000000,
      serial: serial,
      isVideo: relPath.endsWith('.mp4'),
    );

/// A Quark holding five items, largest first, and an admin's usage.
class _FakeQuark {
  final List<api.PhotoItem> library = [
    _photo('users/alice/party.mp4', 5000),
    _photo('Trips/pano.tif', 4000, serial: 'USB1'),
    _photo('users/alice/Camera/a.jpg', 300),
    _photo('b.jpg', 200),
    _photo('c.jpg', 100),
  ];
  final List<String> calls = [];
  final Set<String> failingDeletes = {};

  PhotoStorageController controller() => PhotoStorageController(
    pageSize: 2,
    getUsage: () async {
      calls.add('usage');
      return const PhotoStorageUsage(
        drives: [
          DriveMediaUsage(
            serial: '',
            photoBytes: 600,
            photoCount: 3,
            videoBytes: 5000,
            videoCount: 1,
          ),
          DriveMediaUsage(serial: 'USB1', photoBytes: 4000, photoCount: 1),
        ],
        accounts: [
          AccountMediaUsage(
            name: 'alice',
            drives: [DriveMediaUsage(serial: '', photoBytes: 300)],
          ),
          AccountMediaUsage(
            name: '',
            drives: [DriveMediaUsage(serial: 'USB1', photoBytes: 4000)],
          ),
        ],
        trash: [
          DriveTrashUsage(serial: '', bytes: 700, count: 2),
          DriveTrashUsage(serial: 'USB1', bytes: 50, count: 1),
        ],
      );
    },
    getLargest: ({offset = 0, limit = 50}) async {
      calls.add('page($offset)');
      return api.PaginatedPhotosResponse(
        photos: library.skip(offset).take(limit).toList(),
        total: library.length,
        offset: offset,
        limit: limit,
      );
    },
    listDevices: () async => [_device('USB1', 'Backup drive')],
    deleteFile: (rootDir, fileName, {deviceSerial}) async {
      if (failingDeletes.contains(fileName)) throw const ApiException(500);
      calls.add('delete($rootDir, $fileName, $deviceSerial)');
      library.removeWhere((p) => p.fileName == fileName);
    },
  );
}

void main() {
  test('names each drive and account, and adds up the trash', () async {
    final c = _FakeQuark().controller();
    await c.load();

    expect(c.drives.map((d) => d.label), ['Inside your Quark', 'Backup drive']);
    expect(c.drives.first.videoBytes, 5000);
    expect(c.accounts.map((a) => a.name), ['alice', 'No owner']);
    expect(c.accounts.last.drives.single.label, 'Backup drive');
    expect(c.trashBytes, 750);
  });

  test('pages the biggest items, largest first, worded by place', () async {
    final quark = _FakeQuark();
    final c = quark.controller();
    await c.load();

    expect(c.items.map((i) => i.name), ['party.mp4', 'pano.tif']);
    expect(c.items.first.isVideo, isTrue);
    expect(c.items[1].location, 'Backup drive · Trips');
    expect(c.hasMore, isTrue);

    await c.loadMore();
    await c.loadMore();
    expect(c.items.map((i) => i.sizeBytes), [5000, 4000, 300, 200, 100]);
    expect(c.items[2].location, 'Camera');
    expect(c.hasMore, isFalse);
    expect(quark.calls.where((call) => call.startsWith('page')), [
      'page(0)',
      'page(2)',
      'page(4)',
    ]);
  });

  test('itemFor gives what opening an item needs', () async {
    final c = _FakeQuark().controller();
    await c.load();

    final pano = c.itemFor('USB1:Trips/pano.tif');
    expect(pano?.relPath, 'Trips/pano.tif');
    expect(pano?.serial, 'USB1');
    expect(c.itemFor('nope'), isNull);
  });

  test('deletes the marked items and reports what moved', () async {
    final quark = _FakeQuark();
    final c = quark.controller();
    await c.load();

    c.toggle(':users/alice/party.mp4');
    c.toggle('USB1:Trips/pano.tif');
    final result = await c.deleteSelected();

    expect(result.failed, 0);
    expect(result.movedBytes, 9000);
    expect(quark.calls, contains('delete(users/alice, party.mp4, null)'));
    expect(quark.calls, contains('delete(Trips, pano.tif, USB1)'));
    expect(c.selectedIds, isEmpty);
    expect(c.items.first.name, 'a.jpg');
  });

  test('a failed delete is counted and stays marked', () async {
    final quark = _FakeQuark()..failingDeletes.add('party.mp4');
    final c = quark.controller();
    await c.load();

    c.toggle(':users/alice/party.mp4');
    final result = await c.deleteSelected();

    expect(result, (failed: 1, movedBytes: 0));
    expect(c.selectedIds, {':users/alice/party.mp4'});
  });

  test('a failed load is kept for the page to word', () async {
    final c = PhotoStorageController(
      getUsage: () async => throw const ApiException(500),
      getLargest: ({offset = 0, limit = 50}) async =>
          const api.PaginatedPhotosResponse(
            photos: [],
            total: 0,
            offset: 0,
            limit: 50,
          ),
      listDevices: () async => const [],
    );
    await c.load();

    expect(c.error, isA<ApiException>());
    expect(c.isLoading, isFalse);
  });

  // #5728: the page refreshes when a photo opened from it closes, which must
  // not take the list back to its first page.
  test('loading again keeps as many items as were loaded', () async {
    final quark = _FakeQuark();
    final c = quark.controller();
    await c.load();
    await c.loadMore();
    quark.library.removeAt(0);

    await c.load();
    expect(c.items.map((i) => i.sizeBytes), [4000, 300, 200, 100]);
    expect(c.hasMore, isFalse);
  });
}
