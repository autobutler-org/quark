import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/utils/photo_backup_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What the Quark can honestly say about [device] at [now] (#3569).
///
/// A library the device reported within [PhotoBackupConfig.staleAfter] is
/// compared with the last copy: a photo made after the device last copied
/// anything cannot be on the Quark, and neither can any photo of a device
/// that has copied none. Both times are instants, the photo's by the device's
/// clock and the copy's by the Quark's, so no time zone comes into it.
/// Nothing newer is all "up to date" claims: older photos the person chose
/// not to upload are not counted.
///
/// Without a recent library report there is nothing to compare, and the
/// answer is "can't check", or a warning once the last copy is older than
/// [PhotoBackupConfig.staleAfter] or there never was one.
BackupDeviceStatus photoBackupStatus(PhotoBackupDevice device, DateTime now) {
  final lastUploadAt = device.lastUploadAt;
  final library = device.library;
  final checkedAt = library?.checkedAt;
  bool old(DateTime at) => now.difference(at) > PhotoBackupConfig.staleAfter;

  final newestAt = library?.newestAt;
  final empty = library?.count == 0;
  // A library with photos and no date for the newest cannot be compared.
  if (checkedAt != null && !old(checkedAt) && (empty || newestAt != null)) {
    return !empty && (lastUploadAt == null || newestAt!.isAfter(lastUploadAt))
        ? BackupDeviceStatus.newerOnDevice
        : BackupDeviceStatus.upToDate;
  }
  return lastUploadAt == null || old(lastUploadAt)
      ? BackupDeviceStatus.stale
      : BackupDeviceStatus.cannotCheck;
}

/// What to call a device on [platform], the backup record's platform name.
/// The record holds no model or owner's name, so two phones of one kind read
/// alike and their dates tell them apart.
String photoBackupDeviceName(String platform) => switch (platform) {
  'ios' => 'iPhone or iPad',
  'android' => 'Android phone or tablet',
  'macos' => 'Mac',
  'windows' => 'Windows computer',
  'linux' => 'Linux computer',
  'web' => 'Web browser',
  _ => 'Another device',
};
