import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/utils/photo_backup_config.dart';
import 'package:quark/utils/photo_backup_status.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What the backup check says about a device (#3569): a warning only for
/// what it can tell, and "can't check" rather than a guess for the rest.
void main() {
  final now = DateTime.utc(2026, 12, 2, 12);
  DateTime ago(int days) => now.subtract(Duration(days: days));
  final staleDays = PhotoBackupConfig.staleAfter.inDays;

  BackupDeviceStatus status({
    DateTime? lastUploadAt,
    DeviceLibrary? library,
    String platform = 'ios',
  }) => photoBackupStatus(
    PhotoBackupDevice(
      id: 'phone-3569',
      platform: platform,
      lastUploadAt: lastUploadAt,
      library: library,
    ),
    now,
  );

  test('a photo made after the last copy is not yet on the Quark', () {
    expect(
      status(
        lastUploadAt: ago(3),
        library: DeviceLibrary(count: 900, newestAt: ago(1), checkedAt: now),
      ),
      BackupDeviceStatus.newerOnDevice,
    );
  });

  test('a phone with photos that has copied none is not yet on the Quark', () {
    expect(
      status(
        library: DeviceLibrary(count: 40, newestAt: ago(200), checkedAt: now),
      ),
      BackupDeviceStatus.newerOnDevice,
    );
  });

  test('nothing made since the last copy is up to date, however long ago', () {
    expect(
      status(
        lastUploadAt: ago(staleDays * 3),
        library: DeviceLibrary(
          count: 900,
          newestAt: ago(staleDays * 3 + 1),
          checkedAt: now,
        ),
      ),
      BackupDeviceStatus.upToDate,
    );
    expect(
      status(library: DeviceLibrary(count: 0, checkedAt: now)),
      BackupDeviceStatus.upToDate,
    );
  });

  test("a device that hides its library can't be checked", () {
    expect(
      status(lastUploadAt: ago(2), platform: 'web'),
      BackupDeviceStatus.cannotCheck,
    );
  });

  test('a library with photos but no date for the newest proves nothing', () {
    expect(
      status(
        lastUploadAt: ago(2),
        library: DeviceLibrary(count: 900, checkedAt: now),
      ),
      BackupDeviceStatus.cannotCheck,
    );
  });

  test('a device that has not copied for too long is warned about', () {
    expect(
      status(lastUploadAt: ago(staleDays + 1), platform: 'web'),
      BackupDeviceStatus.stale,
    );
    expect(
      status(lastUploadAt: ago(staleDays - 1), platform: 'web'),
      BackupDeviceStatus.cannotCheck,
    );
  });

  test('an old library report is not trusted to say all is well', () {
    final library = DeviceLibrary(
      count: 900,
      newestAt: ago(staleDays + 20),
      checkedAt: ago(staleDays + 1),
    );
    expect(
      status(lastUploadAt: ago(staleDays + 10), library: library),
      BackupDeviceStatus.stale,
    );
    expect(
      status(lastUploadAt: ago(5), library: library),
      BackupDeviceStatus.cannotCheck,
    );
  });

  test('every platform the record knows has a plain name', () {
    for (final platform in [
      'android',
      'ios',
      'linux',
      'macos',
      'web',
      'windows',
    ]) {
      expect(photoBackupDeviceName(platform), isNot('Another device'));
    }
    expect(photoBackupDeviceName('toaster'), 'Another device');
  });
}
