import 'package:flutter/foundation.dart';

/// How sure the Quark can be that a device's photos are safely on it.
enum BackupDeviceStatus {
  /// The device has photos made after it last copied any, or has copied none.
  newerOnDevice,

  /// The device has not copied a photo in a long while, and its library
  /// could not be checked to say whether that matters.
  stale,

  /// The device cannot say what its photo library holds.
  cannotCheck,

  /// The device's library has nothing made since its last copy.
  upToDate,
}

/// One phone or computer an account copies photos from, as
/// `BackupDeviceList` shows it.
@immutable
class BackupDeviceItem {
  /// Creates a device.
  const BackupDeviceItem({
    required this.id,
    required this.name,
    required this.status,
    this.isThisDevice = false,
    this.photoCount = 0,
    this.lastCopiedAt,
    this.newestPhotoAt,
    this.libraryCount,
    this.libraryCheckedAt,
  });

  /// The device's id, used in its keys and handed back by callbacks.
  final String id;

  /// What to call the device, such as "iPhone or iPad".
  final String name;

  /// What the Quark can say about the device.
  final BackupDeviceStatus status;

  /// Whether this is the device the app is running on.
  final bool isThisDevice;

  /// How many photos from the device are on the Quark.
  final int photoCount;

  /// When the device last copied a photo, or null if it never has.
  final DateTime? lastCopiedAt;

  /// The capture date of the newest photo from the device on the Quark, or
  /// null while it is not known.
  final DateTime? newestPhotoAt;

  /// How many photos the device said its own library holds, or null when it
  /// cannot say.
  final int? libraryCount;

  /// When the device last said so, or null when it never has.
  final DateTime? libraryCheckedAt;
}
