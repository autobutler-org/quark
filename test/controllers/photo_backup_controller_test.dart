import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_backup_controller.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo backup page's controller (#3569): it reports this device's
/// library where it can, lists the account's devices, and removes one.
void main() {
  final now = DateTime.utc(2026, 12, 2, 12);
  const me = 'this-phone-3569';

  /// A Quark that holds [devices] and stores library reports as sent.
  ({
    PhotoBackupController controller,
    List<String> calls,
    List<PhotoBackupDevice> devices,
  })
  build({
    List<PhotoBackupDevice> devices = const [],
    DeviceLibrary? library,
    bool libraryThrows = false,
    bool reportFails = false,
    Object? listError,
    Object? forgetError,
    String platform = 'ios',
  }) {
    final held = [...devices];
    final calls = <String>[];
    final controller = PhotoBackupController(
      deviceId: () async => me,
      platform: () => platform,
      now: () => now,
      readLibrary: ({prompt = false}) async {
        calls.add('read(prompt: $prompt)');
        if (libraryThrows) throw StateError('no plugin');
        return library;
      },
      reportLibrary: (id, platform, reported) async {
        calls.add('report($id, $platform, ${reported?.count})');
        if (reportFails) throw const ApiException(500);
        final old = held.where((d) => d.id == id).firstOrNull;
        held
          ..removeWhere((d) => d.id == id)
          ..add(
            PhotoBackupDevice(
              id: id,
              platform: platform,
              photoCount: old?.photoCount ?? 0,
              lastUploadAt: old?.lastUploadAt,
              library: reported == null
                  ? null
                  : DeviceLibrary(
                      count: reported.count,
                      newestAt: reported.newestAt,
                      checkedAt: now,
                    ),
            ),
          );
      },
      listDevices: () async {
        calls.add('list');
        if (listError != null) throw listError;
        return [...held];
      },
      forgetDevice: (id) async {
        calls.add('forget($id)');
        if (forgetError != null) throw forgetError;
        held.removeWhere((d) => d.id == id);
      },
    );
    addTearDown(controller.dispose);
    return (controller: controller, calls: calls, devices: held);
  }

  test('a phone reports its library first, so it is listed and compared '
      'before it has copied anything', () async {
    final quark = build(
      library: DeviceLibrary(count: 40, newestAt: now),
      devices: [
        PhotoBackupDevice(
          id: 'old-laptop',
          platform: 'macos',
          photoCount: 12,
          lastUploadAt: now.subtract(const Duration(days: 2)),
        ),
      ],
    );
    await quark.controller.load();

    expect(quark.calls, ['read(prompt: true)', 'report($me, ios, 40)', 'list']);
    final devices = quark.controller.devices;
    expect([for (final d in devices) d.id], [me, 'old-laptop']);
    expect(devices.first.isThisDevice, isTrue);
    expect(devices.first.name, 'iPhone or iPad');
    expect(devices.first.status, BackupDeviceStatus.newerOnDevice);
    expect(devices.first.libraryCount, 40);
    expect(devices.last.isThisDevice, isFalse);
    expect(devices.last.status, BackupDeviceStatus.cannotCheck);
    expect(devices.last.libraryCount, isNull);
    expect(quark.controller.error, isNull);
    expect(quark.controller.isLoading, isFalse);
  });

  test('a device that cannot read its library is not registered by '
      'looking', () async {
    final quark = build(platform: 'web');
    await quark.controller.load();
    expect(quark.calls, ['read(prompt: true)', 'list']);
    expect(quark.controller.devices, isEmpty);
  });

  test('a phone that lost access to its library clears its old report, '
      'rather than leave it looking current', () async {
    final quark = build(
      devices: [
        PhotoBackupDevice(
          id: me,
          platform: 'ios',
          photoCount: 5,
          lastUploadAt: now,
          library: DeviceLibrary(count: 5, newestAt: now, checkedAt: now),
        ),
      ],
    );
    await quark.controller.load();
    expect(quark.calls, [
      'read(prompt: true)',
      'list',
      'report($me, ios, null)',
      'list',
    ]);
    expect(quark.controller.devices.single.libraryCount, isNull);
    expect(
      quark.controller.devices.single.status,
      BackupDeviceStatus.cannotCheck,
    );
  });

  test('a library that cannot be read or reported still lists the '
      'devices', () async {
    for (final quark in [
      build(libraryThrows: true),
      build(library: const DeviceLibrary(count: 3), reportFails: true),
    ]) {
      await quark.controller.load();
      expect(quark.calls.last, 'list');
      expect(quark.controller.error, isNull);
    }
  });

  test('a failed list is an error the page can word', () async {
    final quark = build(listError: const ApiException(500));
    await quark.controller.load();
    expect(quark.controller.error, isA<ApiException>());
    expect(quark.controller.errorAction, 'check your photo backup');
    expect(quark.controller.isLoading, isFalse);
  });

  test('removing a device drops it from the list', () async {
    final quark = build(
      platform: 'web',
      devices: const [
        PhotoBackupDevice(id: 'old-phone-1', platform: 'android'),
        PhotoBackupDevice(id: 'old-phone-2', platform: 'android'),
      ],
    );
    await quark.controller.load();
    await quark.controller.forget('old-phone-1');
    expect(quark.calls.last, 'forget(old-phone-1)');
    expect([for (final d in quark.controller.devices) d.id], ['old-phone-2']);
    expect(quark.controller.forgettingId, isNull);
  });

  test('a device that could not be removed stays, with an error', () async {
    final quark = build(
      platform: 'web',
      devices: const [PhotoBackupDevice(id: 'old-phone-1', platform: 'ios')],
      forgetError: const ApiException(500),
    );
    await quark.controller.load();
    await quark.controller.forget('old-phone-1');
    expect(quark.controller.devices, hasLength(1));
    expect(quark.controller.errorAction, 'remove the device');
    expect(quark.controller.forgettingId, isNull);
  });
}
