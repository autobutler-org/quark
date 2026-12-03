import 'package:flutter/foundation.dart';
import 'package:quark/services/backup_device_identity.dart';
import 'package:quark/services/device_photo_library.dart';
import 'package:quark/services/photo_backup_service.dart';
import 'package:quark/utils/photo_backup_config.dart';

/// Tells the Quark what this device just copied, so the backup check can say
/// what is safely on it (#3569).
class PhotoBackupReporter {
  const PhotoBackupReporter._();

  /// Records that this device copied the photos that landed at [relPaths] on
  /// the storage device with [serial], then reports the phone's own library
  /// if it may already be read, so the comparison is current.
  ///
  /// Never throws: the photos are on the Quark whether or not the record of
  /// them is, and a failed report must not read as a failed upload. A missed
  /// report makes the check say less, never more.
  static Future<void> recordUploads(
    List<String> relPaths, {
    String? serial,
  }) async {
    if (relPaths.isEmpty) return;
    try {
      final id = await BackupDeviceIdentity.id();
      final platform = BackupDeviceIdentity.platform;
      const size = PhotoBackupConfig.maxPathsPerReport;
      for (var start = 0; start < relPaths.length; start += size) {
        await PhotoBackupService.recordUploads(
          id,
          platform,
          relPaths.skip(start).take(size).toList(),
          serial: serial,
        );
      }
      final library = await readDevicePhotoLibrary();
      if (library != null) {
        await PhotoBackupService.reportLibrary(id, platform, library);
      }
    } catch (e) {
      debugPrint('[photo_backup_reporter.dart] Not recorded: $e');
    }
  }
}
