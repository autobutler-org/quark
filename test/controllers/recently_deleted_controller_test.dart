import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/recently_deleted_controller.dart';
import 'package:quark/models/trash_item.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/error_text.dart';

final _now = DateTime.utc(2026, 12, 3, 12);

StorageDevice _device(String serial, {bool internal = false}) => StorageDevice(
  name: serial,
  devicePath: '/dev/$serial',
  mountPoint: '/mnt/$serial',
  fileSystem: 'ext4',
  totalBytes: 1,
  usedBytes: 0,
  availableBytes: 1,
  isInternal: internal,
  isEnabled: true,
  serial: serial,
);

TrashPhoto _photo(
  String name, {
  String trashName = 't1',
  String path = '',
  int daysAgo = 0,
  String serial = '',
  bool expires = true,
}) {
  final trashedAt = _now.subtract(Duration(days: daysAgo, hours: 1));
  return TrashPhoto(
    trashName: trashName,
    path: path,
    name: name,
    originalPath: 'camera/$name',
    trashedAt: trashedAt,
    expiresAt: expires
        ? trashedAt.add(const Duration(days: 30))
        : DateTime.fromMillisecondsSinceEpoch(0),
    deviceSerial: serial,
  );
}

/// A Quark with an internal disk and a USB drive, each with a trash.
class _Trash {
  Map<String, List<TrashPhoto>> photos = {
    '': [_photo('beach.jpg', daysAgo: 3)],
    'usb': [
      _photo(
        'cake.png',
        trashName: 'party',
        path: '2024/cake.png',
        serial: 'usb',
      ),
    ],
  };
  final Set<String> failing = {};
  Object? restoreError;
  Completer<void>? restoreGate;
  final List<String> calls = [];

  RecentlyDeletedController controller() => RecentlyDeletedController(
    clock: () => _now,
    listDevices: () async => [
      _device('', internal: true),
      _device('usb'),
      // No serial: the API would read it as the internal disk.
      _device(''),
    ],
    listPhotos: (serial) async {
      calls.add('list($serial)');
      if (failing.contains(serial)) throw const ApiException(500);
      return photos[serial] ?? const [];
    },
    restore: (serial, items) async {
      calls.add('restore($serial, ${items.join(',')})');
      await restoreGate?.future;
      final error = restoreError;
      if (error != null) throw error;
      return const [];
    },
    deletePermanently: (serial, items) async {
      calls.add('delete($serial, ${items.join(',')})');
      return items.length;
    },
    thumbnailUrl: (path, {String? serial, String? size}) =>
        Uri.parse('https://quark.local/thumb/$serial/$path'),
  );
}

void main() {
  test('lists every device\'s trashed photos, newest first', () async {
    final trash = _Trash();
    final c = trash.controller();
    expect(c.isLoading, isTrue);
    expect(c.count, isNull);

    await c.refresh();

    expect(trash.calls, ['list()', 'list(usb)']);
    expect(c.isLoading, isFalse);
    expect(c.count, 2);
    final photos = c.photos;
    expect([for (final p in photos) p.name], ['cake.png', 'beach.jpg']);
    expect(photos.last.deletedDaysAgo, 3);
    expect(photos.last.daysLeft, 27);
  });

  test('serves a thumbnail from the photo\'s place in the trash', () async {
    final c = _Trash().controller();
    await c.refresh();

    final cake = c.photos.first.id;
    expect(
      c.thumbnailUrl(cake),
      Uri.parse('https://quark.local/thumb/usb/.trash/party/2024/cake.png'),
    );
    expect(
      c.thumbnailUrl(c.photos.last.id),
      Uri.parse('https://quark.local/thumb//.trash/t1'),
    );
  });

  test('has no days left for a trash with no expiry', () async {
    final trash = _Trash()
      ..photos = {
        '': [_photo('beach.jpg', expires: false)],
      };
    final c = trash.controller();
    await c.refresh();

    expect(c.photos.single.daysLeft, isNull);
  });

  test('restores a photo from its device and takes it off the list', () async {
    final trash = _Trash()..restoreGate = Completer<void>();
    final c = trash.controller();
    await c.refresh();
    final cake = c.photos.first.id;

    final restoring = c.restore(cake);
    expect(c.busyIds, {cake});
    // A second tap while it runs sends nothing.
    await c.restore(cake);
    trash.restoreGate!.complete();
    await restoring;

    expect(trash.calls.last, 'restore(usb, party/2024/cake.png)');
    expect(
      trash.calls.where((call) => call.startsWith('restore')),
      hasLength(1),
    );
    expect(c.busyIds, isEmpty);
    expect([for (final p in c.photos) p.name], ['beach.jpg']);
  });

  test('a refused restore keeps the photo and throws', () async {
    final trash = _Trash()..restoreError = const ApiException(409);
    final c = trash.controller();
    await c.refresh();

    await expectLater(
      c.restore(c.photos.last.id),
      throwsA(isA<ApiException>()),
    );

    expect(c.count, 2);
    expect(c.busyIds, isEmpty);
  });

  test('deletes a photo for good', () async {
    final trash = _Trash();
    final c = trash.controller();
    await c.refresh();

    await c.deleteForever(c.photos.last.id);

    expect(trash.calls.last, 'delete(, t1)');
    expect([for (final p in c.photos) p.name], ['cake.png']);
  });

  test('one device failing leaves the others listed', () async {
    final trash = _Trash()..failing.add('usb');
    final c = trash.controller();
    await c.refresh();

    expect(c.error, isNull);
    expect([for (final p in c.photos) p.name], ['beach.jpg']);
  });

  test('every device failing is an error until one answers', () async {
    final trash = _Trash()..failing.addAll(['', 'usb']);
    final c = trash.controller();
    await c.refresh();

    expect(c.error, isA<ApiException>());
    expect(c.isLoading, isFalse);

    trash.failing.clear();
    await c.refresh();
    expect(c.error, isNull);
    expect(c.count, 2);

    // Once listed, a failed refresh keeps what showed.
    trash.failing.addAll(['', 'usb']);
    await c.refresh();
    expect(c.error, isNull);
    expect(c.count, 2);
  });
}
