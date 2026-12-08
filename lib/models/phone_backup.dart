/// Models for phone backup (#4162): the settings, one asset in the phone's
/// photo library, the files it is made of, the ledger of what the Quark
/// already holds, and what the phone did when asked to free up space (#4168).
library;

import 'package:quark/services/upload_chunk_source.dart';

/// What the user chose under Settings > Phone backup, kept on the phone for
/// one Quark and one account.
class PhoneBackupSettings {
  /// Creates the settings. The defaults are a backup that is off.
  const PhoneBackupSettings({
    this.enabled = false,
    this.serial,
    this.phoneName = '',
    this.wifiOnly = true,
    this.chargingOnly = false,
  });

  /// Reads what [toJson] wrote. Anything missing or mistyped takes its
  /// default.
  factory PhoneBackupSettings.fromJson(Map<String, dynamic> json) {
    final enabled = json['enabled'];
    final serial = json['serial'];
    final phoneName = json['phoneName'];
    final wifiOnly = json['wifiOnly'];
    final chargingOnly = json['chargingOnly'];
    return PhoneBackupSettings(
      enabled: enabled is bool && enabled,
      serial: serial is String ? serial : null,
      phoneName: phoneName is String ? phoneName : '',
      wifiOnly: wifiOnly is! bool || wifiOnly,
      chargingOnly: chargingOnly is bool && chargingOnly,
    );
  }

  /// Whether backup runs at all.
  final bool enabled;

  /// The storage device the photos go to: `''` for built-in storage, a
  /// drive's serial, or null before one has been chosen.
  final String? serial;

  /// The folder name this phone's photos land under. Empty until the user
  /// or the device model names it.
  final String phoneName;

  /// Whether a run waits for Wi-Fi. On by default.
  final bool wifiOnly;

  /// Whether a background run waits for the phone to be charging (#4164).
  /// Off by default. A run the app starts while it is open ignores it.
  final bool chargingOnly;

  /// A copy with the given fields replaced.
  PhoneBackupSettings copyWith({
    bool? enabled,
    String? serial,
    String? phoneName,
    bool? wifiOnly,
    bool? chargingOnly,
  }) => PhoneBackupSettings(
    enabled: enabled ?? this.enabled,
    serial: serial ?? this.serial,
    phoneName: phoneName ?? this.phoneName,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    chargingOnly: chargingOnly ?? this.chargingOnly,
  );

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'serial': ?serial,
    'phoneName': phoneName,
    'wifiOnly': wifiOnly,
    'chargingOnly': chargingOnly,
  };
}

/// How much of the photo library the phone lets the app read.
enum PhoneBackupAccess {
  /// Every photo and video.
  full,

  /// Only the ones the user picked.
  limited,

  /// None.
  denied,
}

/// One photo or video in the phone's library, as a listing describes it. No
/// file has been opened yet.
class PhoneBackupAsset {
  /// Creates an asset.
  const PhoneBackupAsset({
    required this.id,
    required this.modified,
    required this.created,
    this.isLivePhoto = false,
    this.isFavorite = false,
  });

  /// The library's own id for the asset. Stable across launches.
  final String id;

  /// When the asset last changed on the phone. An edit moves it.
  final DateTime modified;

  /// When the photo was taken, which picks its year and month folder.
  final DateTime created;

  /// Whether the asset is an iOS Live Photo: a still and a short video.
  final bool isLivePhoto;

  /// Whether the asset is a favorite in the phone's own gallery, which
  /// freeing up space leaves alone unless asked (#4168).
  final bool isFavorite;
}

/// One file of an asset, open for hashing and upload.
class PhoneBackupFile {
  /// Creates a file.
  const PhoneBackupFile({
    required this.part,
    required this.name,
    required this.source,
    required this.hash,
    this.path,
  });

  /// [part] of an asset's only or main file.
  static const String mainPart = '';

  /// [part] of a Live Photo's video.
  static const String livePart = 'live';

  /// Which of the asset's files this is: [mainPart] or [livePart].
  final String part;

  /// The file's original name, extension included.
  final String name;

  /// The original bytes, read a range at a time.
  final UploadChunkSource source;

  /// Streams the file through SHA-256 and answers lowercase hex. The file is
  /// never held whole.
  final Future<String> Function() hash;

  /// Where the file sits in the app's own container, so a background upload
  /// can read it after the app is suspended (#4164). Null when it is not a
  /// file the app can hand over.
  final String? path;
}

/// What opening an asset gave.
sealed class PhoneBackupOpened {
  const PhoneBackupOpened();
}

/// The asset's files, ready to read. [release] frees them and must be called
/// once the caller is done.
class PhoneBackupFiles extends PhoneBackupOpened {
  /// Creates the result.
  const PhoneBackupFiles(this.files, {required this.release});

  /// The main file first, then a Live Photo's video.
  final List<PhoneBackupFile> files;

  /// Frees the handles and any temporary copy the platform made. Never
  /// touches the photo library.
  final Future<void> Function() release;
}

/// The original is only in iCloud, so there is nothing on the phone to read.
class PhoneBackupInICloud extends PhoneBackupOpened {
  /// Creates the result.
  const PhoneBackupInICloud();
}

/// The phone could not hand over the asset's file.
class PhoneBackupUnreadable extends PhoneBackupOpened {
  /// Creates the result.
  const PhoneBackupUnreadable();
}

/// What the phone did when asked to remove photos from its library (#4168).
sealed class PhoneFreeUpDeletion {
  const PhoneFreeUpDeletion();
}

/// The phone removed [ids], into its own recently deleted items. Empty when
/// the person said no to the phone's prompt.
class PhoneFreeUpDeleted extends PhoneFreeUpDeletion {
  /// Creates the result.
  const PhoneFreeUpDeleted(this.ids);

  /// The assets the phone removed.
  final List<String> ids;
}

/// The phone has no trash to move photos into (Android 10 and earlier), so
/// nothing was removed.
class PhoneFreeUpUnsupported extends PhoneFreeUpDeletion {
  /// Creates the result.
  const PhoneFreeUpUnsupported();
}

/// One file the Quark is known to hold, as the ledger records it.
class PhoneBackupLedgerEntry {
  /// Creates an entry.
  const PhoneBackupLedgerEntry({
    required this.assetId,
    required this.part,
    required this.modified,
    required this.size,
    required this.sha256,
    required this.path,
    this.serial,
    this.dated = false,
  });

  /// Reads what [toJson] wrote, or null when [json] is not an entry.
  static PhoneBackupLedgerEntry? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final assetId = json['id'];
    final part = json['part'];
    final modified = json['modified'];
    final size = json['size'];
    final sha256 = json['sha256'];
    final path = json['path'];
    final serial = json['serial'];
    final dated = json['dated'];
    if (assetId is! String ||
        assetId.isEmpty ||
        modified is! int ||
        size is! int ||
        sha256 is! String) {
      return null;
    }
    return PhoneBackupLedgerEntry(
      assetId: assetId,
      part: part is String ? part : PhoneBackupFile.mainPart,
      modified: DateTime.fromMillisecondsSinceEpoch(modified),
      size: size,
      sha256: sha256,
      path: path is String ? path : '',
      serial: serial is String ? serial : null,
      dated: dated is bool && dated,
    );
  }

  /// The asset the file belongs to.
  final String assetId;

  /// Which of the asset's files: see [PhoneBackupFile.part].
  final String part;

  /// The asset's modification date when the file was backed up.
  final DateTime modified;

  /// The file's size in bytes.
  final int size;

  /// The file's SHA-256, lowercase hex.
  final String sha256;

  /// Where the upload landed on the Quark. Empty when the Quark already knew
  /// the hash and nothing was uploaded.
  final String path;

  /// The storage device [path] landed on: `''` for built-in storage, a
  /// drive's serial, or null when nothing was uploaded or the entry was
  /// written before devices were recorded.
  final String? serial;

  /// Whether the file at [path] has been given the photo's capture date as
  /// its modification time (#4170). False for an entry written before that,
  /// which a later run dates.
  final bool dated;

  /// This entry with [dated] set.
  PhoneBackupLedgerEntry asDated() => PhoneBackupLedgerEntry(
    assetId: assetId,
    part: part,
    modified: modified,
    size: size,
    sha256: sha256,
    path: path,
    serial: serial,
    dated: true,
  );

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'id': assetId,
    'part': part,
    'modified': modified.millisecondsSinceEpoch,
    'size': size,
    'sha256': sha256,
    'path': path,
    'serial': ?serial,
    if (dated) 'dated': true,
  };
}

/// Where a backup run stands.
enum PhoneBackupPhase {
  /// No run has finished since the app opened.
  idle,

  /// A run is going.
  running,

  /// The last run got through the whole library.
  finished,

  /// The last run stopped because the Quark could not be reached. The next
  /// one carries on from where it stopped.
  interrupted,

  /// Wi-Fi only is on and the phone is not on Wi-Fi.
  waitingForWifi,

  /// The phone does not let the app read the photo library.
  needsAccess,

  /// The chosen storage device is not connected or not enabled, or none has
  /// been chosen.
  needsDevice,
}

/// What Photos shows about backup: the phase and its counts.
class PhoneBackupStatus {
  /// Creates a status.
  const PhoneBackupStatus({
    this.phase = PhoneBackupPhase.idle,
    this.total = 0,
    this.backedUp = 0,
    this.failed = 0,
    this.waitingOnICloud = 0,
    this.finishedAt,
  });

  /// Where the run stands.
  final PhoneBackupPhase phase;

  /// Photos and videos in the phone's library.
  final int total;

  /// How many of them the Quark holds.
  final int backedUp;

  /// How many the last run could not back up.
  final int failed;

  /// How many the last run skipped because the original is only in iCloud.
  final int waitingOnICloud;

  /// When the last run ended, null while none has.
  final DateTime? finishedAt;
}
