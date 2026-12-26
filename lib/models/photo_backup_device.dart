import 'package:quark/models/backup_status.dart';

/// What a device read from its own photo library (#3569, #3701).
class DeviceLibrary {
  /// Creates a library holding [count] photos and videos.
  const DeviceLibrary({
    required this.count,
    this.access,
    this.safeCount,
    this.pendingCount,
    this.failedCount,
    this.waitingICloudCount,
    this.removedOnQuarkCount,
    this.newestAt,
    this.newestSafeAt,
    this.checkedAt,
  });

  /// Permission scope the device reported (`full`, `limited`, `denied`,
  /// `unsupported`), or null for older reports.
  final BackupLibraryAccess? access;

  /// How many photos and videos the library holds.
  final int count;

  /// How many items on the device the Quark confirmed safe by content hash.
  final int? safeCount;

  /// How many items on the device are not yet safe on the Quark.
  final int? pendingCount;

  /// How many items failed to back up on the last attempt.
  final int? failedCount;

  /// How many items exist only in iCloud.
  final int? waitingICloudCount;

  /// How many previously backed-up items were deleted on the Quark.
  final int? removedOnQuarkCount;

  /// When the newest of them was made, or null for an empty library.
  final DateTime? newestAt;

  /// The newest capture date among the items confirmed safe on the Quark.
  final DateTime? newestSafeAt;

  /// When the device told the Quark so, by the Quark's clock. Null on a
  /// library just read and not yet reported.
  final DateTime? checkedAt;
}

/// One device an account copies photos from, as
/// `GET /api/v1/photos/backup-devices` lists it (#3569, #3701): what the Quark
/// holds from it, beside what the device last said about its own library.
class PhotoBackupDevice {
  /// Creates a device.
  const PhotoBackupDevice({
    required this.id,
    required this.platform,
    this.label = '',
    this.backupEnabled = false,
    this.targetSerial = '',
    this.targetDriveOnline = true,
    this.photoCount = 0,
    this.deletedSinceReport = 0,
    this.lastUploadAt,
    this.lastFinishedAt,
    this.newestTakenAt,
    this.library,
  });

  /// Parses one entry of the response's `devices`.
  factory PhotoBackupDevice.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final platform = json['platform'];
    if (id is! String || platform is! String) {
      throw const FormatException('Invalid backup device');
    }
    final library = json['library'];
    return PhotoBackupDevice(
      id: id,
      label: json['label'] as String? ?? '',
      platform: platform,
      backupEnabled: json['backupEnabled'] as bool? ?? false,
      targetSerial: json['targetSerial'] as String? ?? '',
      targetDriveOnline: json['targetDriveOnline'] as bool? ?? true,
      photoCount: (json['photoCount'] as num?)?.toInt() ?? 0,
      deletedSinceReport: (json['deletedSinceReport'] as num?)?.toInt() ?? 0,
      lastUploadAt: _date(json['lastUploadAt']),
      lastFinishedAt: _date(json['lastFinishedAt']),
      newestTakenAt: _date(json['newestTakenAt']),
      library: library is Map<String, dynamic>
          ? DeviceLibrary(
              access: BackupLibraryAccess.parse(library['access']),
              count: (library['count'] as num?)?.toInt() ?? 0,
              safeCount: (library['safeCount'] as num?)?.toInt(),
              pendingCount: (library['pendingCount'] as num?)?.toInt(),
              failedCount: (library['failedCount'] as num?)?.toInt(),
              waitingICloudCount: (library['waitingICloudCount'] as num?)
                  ?.toInt(),
              removedOnQuarkCount: (library['removedOnQuarkCount'] as num?)
                  ?.toInt(),
              newestAt: _date(library['newestAt']),
              newestSafeAt: _date(library['newestSafeAt']),
              checkedAt: _date(library['checkedAt']),
            )
          : null,
    );
  }

  /// The id the app made up on that device.
  final String id;

  /// User-chosen name for the phone (for example `"Mom's iPhone"`), or empty.
  final String label;

  /// `android`, `ios`, `linux`, `macos`, `web` or `windows`.
  final String platform;

  /// Whether automatic phone backup is turned on for this device.
  final bool backupEnabled;

  /// Storage device serial the device backs up to, empty for built-in storage.
  final String targetSerial;

  /// Whether [targetSerial] is currently plugged into the Quark.
  final bool targetDriveOnline;

  /// How many photos the device copied that are still on the Quark.
  final int photoCount;

  /// How many of this device's uploaded photos were deleted on the Quark after
  /// its last library report.
  final int deletedSinceReport;

  /// When the device last copied a photo, or null if it never has.
  final DateTime? lastUploadAt;

  /// When a full backup run last finished on this device.
  final DateTime? lastFinishedAt;

  /// The latest capture date among the copied photos, as the photo's own
  /// data spells it, with no time zone: good for showing a day, not for
  /// comparing against a clock. Null while the Quark has read none.
  final DateTime? newestTakenAt;

  /// What the device last said its library holds, or null for a device that
  /// cannot read it.
  final DeviceLibrary? library;

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.parse(raw) : null;
}

/// Full response from `GET /api/v1/photos/backup-devices` (#3701): per-device
/// records plus the account-level library index and offline-drive summary.
class BackupDevicesStatusResponse {
  /// Creates a response.
  const BackupDevicesStatusResponse({
    required this.devices,
    this.library = const BackupLibrarySummary(),
  });

  /// Account devices, oldest first.
  final List<PhotoBackupDevice> devices;

  /// Account-level library index and offline-drive state.
  final BackupLibrarySummary library;
}
