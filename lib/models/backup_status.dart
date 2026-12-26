import 'package:quark/models/phone_backup.dart';

/// How much of a device's own photo library Quark is allowed to read (#3701).
enum BackupLibraryAccess {
  /// Full access to the device's photo and video library.
  full('full'),

  /// Only the photos and videos the user explicitly selected.
  limited('limited'),

  /// Photo library access was denied by the user.
  denied('denied'),

  /// Platform cannot inspect a local photo library (for example a browser).
  unsupported('unsupported');

  const BackupLibraryAccess(this.wireValue);

  /// Wire string sent to and read from `/api/v1/photos/backup-devices`.
  final String wireValue;

  /// Parses [raw] from JSON, returning null when absent or unrecognized.
  static BackupLibraryAccess? parse(Object? raw) => switch (raw) {
    'full' => BackupLibraryAccess.full,
    'limited' => BackupLibraryAccess.limited,
    'denied' => BackupLibraryAccess.denied,
    'unsupported' => BackupLibraryAccess.unsupported,
    _ => null,
  };
}

/// Category of a photo library or shared album shown in the per-library backup
/// status view (#3701).
enum BackupLibraryKind {
  /// The signed-in account's personal photo library.
  personal('personal'),

  /// The household shared library (#4181).
  sharedLibrary('shared_library'),

  /// A shared album (#1952) owned by or shared with this account.
  sharedAlbum('shared_album'),

  /// A local phone album or secondary library tracked on the device.
  phoneLibrary('phone_library');

  const BackupLibraryKind(this.wireValue);

  /// Wire value returned by `GET /api/v1/photos/backup-devices`.
  final String wireValue;

  /// Parses [raw] from JSON, defaulting to [BackupLibraryKind.personal].
  static BackupLibraryKind parse(Object? raw) => switch (raw) {
    'shared_library' => BackupLibraryKind.sharedLibrary,
    'shared_album' => BackupLibraryKind.sharedAlbum,
    'phone_library' => BackupLibraryKind.phoneLibrary,
    _ => BackupLibraryKind.personal,
  };
}

/// Plain-English reason why one photo or video is not yet safely stored on the
/// Quark (#3701). `Errors.backupStatusNotYetReason` turns each into user copy.
enum BackupNotYetReason {
  /// Wi-Fi only is enabled and the phone is waiting for a Wi-Fi connection.
  waitingForWifi,

  /// The file on the phone was edited or changed after it was uploaded.
  fileChangedSinceUpload,

  /// The photo was previously backed up, then deleted or trashed on the Quark.
  deletedOnQuark,

  /// The original lives only in iCloud and must download on the phone first.
  waitingOnICloud,

  /// The chosen external storage drive on the Quark is unplugged.
  waitingForDrive,

  /// Waiting in queue for the next backup run.
  waitingToBackUp,

  /// Actively uploading to the Quark right now.
  uploading,

  /// The phone could not open the file.
  unreadable,

  /// The file has 0 bytes.
  emptyFile,

  /// The uploaded checksum did not match the phone's hash.
  checksumMismatch,

  /// The Quark refused the upload.
  refused,

  /// The upload was canceled.
  canceled,

  /// The upload session kept expiring before finishing.
  expired,

  /// iCloud did not hand over the original.
  notDownloaded,
}

/// Progress snapshot emitted while checking a large library in bounded hash
/// batches (#3701), shown as a plain-English progress message instead of an
/// indeterminate spinner.
class BackupStatusCheckProgress {
  /// Creates a check progress snapshot.
  const BackupStatusCheckProgress({
    required this.checked,
    required this.total,
    required this.message,
  });

  /// Number of hashes checked so far.
  final int checked;

  /// Total unique hashes being checked in this sweep.
  final int total;

  /// Plain-English progress sentence (for example
  /// `"Checking 12,000 of 100,000 photos…"`).
  final String message;

  /// Determinate completion fraction in `[0.0, 1.0]`, or null when [total] is 0.
  double? get fraction => total <= 0 ? null : (checked / total).clamp(0.0, 1.0);
}

/// One local photo or video tracked across a phone's libraries or shared
/// albums so backup status can recompute incrementally after deletes and edits
/// without a full rescan (#3701).
class BackupStatusPhotoRecord {
  /// Creates a tracked photo record.
  const BackupStatusPhotoRecord({
    required this.id,
    required this.libraryId,
    required this.libraryName,
    required this.fileName,
    required this.sha256,
    required this.modified,
    this.libraryKind = BackupLibraryKind.personal,
    this.uploadedSha256,
    this.uploadedModified,
    this.isSafe = false,
    this.removedOnQuark = false,
    this.waitingOnICloud = false,
    this.waitingForWifi = false,
    this.waitingForDrive = false,
    this.uploading = false,
    this.failureReason,
  });

  /// Stable asset identifier on the phone.
  final String id;

  /// Library or shared album identifier this item belongs to.
  final String libraryId;

  /// Plain-English library or shared album name.
  final String libraryName;

  /// Category of the library or shared album.
  final BackupLibraryKind libraryKind;

  /// Display filename (for example `"IMG_4812.HEIC"`).
  final String fileName;

  /// Current SHA-256 content hash of the file on the phone (empty if unknown).
  final String sha256;

  /// Current modification timestamp on the phone.
  final DateTime modified;

  /// SHA-256 hash that was previously confirmed safe on the Quark, if any.
  final String? uploadedSha256;

  /// Modification timestamp when [uploadedSha256] was confirmed safe, if any.
  final DateTime? uploadedModified;

  /// Whether the current bytes are confirmed safe on the Quark.
  final bool isSafe;

  /// Whether reconciliation found the uploaded hash deleted on the Quark.
  final bool removedOnQuark;

  /// Whether the original is currently only in iCloud.
  final bool waitingOnICloud;

  /// Whether backup is waiting for Wi-Fi before uploading this item.
  final bool waitingForWifi;

  /// Whether the target storage drive on the Quark is currently unplugged.
  final bool waitingForDrive;

  /// Whether this item is actively uploading now.
  final bool uploading;

  /// Last upload failure reason, if any.
  final PhoneBackupFailureReason? failureReason;

  /// Returns a copy with selected fields replaced.
  BackupStatusPhotoRecord copyWith({
    String? sha256,
    DateTime? modified,
    String? uploadedSha256,
    DateTime? uploadedModified,
    bool? isSafe,
    bool? removedOnQuark,
    bool? waitingOnICloud,
    bool? waitingForWifi,
    bool? waitingForDrive,
    bool? uploading,
    PhoneBackupFailureReason? failureReason,
    bool clearFailure = false,
  }) => BackupStatusPhotoRecord(
    id: id,
    libraryId: libraryId,
    libraryName: libraryName,
    libraryKind: libraryKind,
    fileName: fileName,
    sha256: sha256 ?? this.sha256,
    modified: modified ?? this.modified,
    uploadedSha256: uploadedSha256 ?? this.uploadedSha256,
    uploadedModified: uploadedModified ?? this.uploadedModified,
    isSafe: isSafe ?? this.isSafe,
    removedOnQuark: removedOnQuark ?? this.removedOnQuark,
    waitingOnICloud: waitingOnICloud ?? this.waitingOnICloud,
    waitingForWifi: waitingForWifi ?? this.waitingForWifi,
    waitingForDrive: waitingForDrive ?? this.waitingForDrive,
    uploading: uploading ?? this.uploading,
    failureReason: clearFailure ? null : (failureReason ?? this.failureReason),
  );
}

/// Answer from `POST /api/v1/photos/known-hashes` (#3701): which asked SHA-256
/// hashes are safely stored on an online drive, which sit on unplugged USB
/// drives, whether the server hash index pass is complete, and the current
/// library hash epoch.
class BackupHashesResult {
  /// Creates a hash-check result.
  const BackupHashesResult({
    required this.known,
    this.unavailable = const {},
    this.indexComplete = true,
    this.hashEpoch = 0,
  });

  /// Empty answer when no hashes were asked about.
  static const BackupHashesResult empty = BackupHashesResult(known: {});

  /// Hashes confirmed stored on an online drive and readable by the account.
  final Set<String> known;

  /// Hashes stored for readable files on currently unplugged external drives.
  final Set<String> unavailable;

  /// Whether the Quark's background hash index pass is idle.
  final bool indexComplete;

  /// Monotonic photo library hash epoch from the Quark.
  final int hashEpoch;
}

/// One server-reported library or shared album bucket inside
/// [BackupLibrarySummary] (#3701).
class BackupLibraryBucket {
  /// Creates a server library bucket.
  const BackupLibraryBucket({
    required this.id,
    required this.name,
    required this.kind,
    this.itemCount = 0,
    this.ownerUsername = '',
  });

  /// Parses one entry of `library.libraries`.
  factory BackupLibraryBucket.fromJson(Map<String, dynamic> json) =>
      BackupLibraryBucket(
        id: json['id'] as String? ?? 'personal',
        name: json['name'] as String? ?? 'Personal library',
        kind: BackupLibraryKind.parse(json['kind']),
        itemCount: (json['itemCount'] as num?)?.toInt() ?? 0,
        ownerUsername: json['ownerUsername'] as String? ?? '',
      );

  /// Stable identifier (`"personal"`, `"shared_library"`, or `"album:<id>"`).
  final String id;

  /// Plain-English library or shared album name.
  final String name;

  /// Library category.
  final BackupLibraryKind kind;

  /// Count of readable indexed photos and videos in this library on the Quark.
  final int itemCount;

  /// Owner username for shared albums owned by another household member.
  final String ownerUsername;
}

/// Account-level library totals, per-library breakdown, index progress, and
/// offline-drive summary returned alongside `GET /api/v1/photos/backup-devices`
/// (#3701).
class BackupLibrarySummary {
  /// Creates a library summary.
  const BackupLibrarySummary({
    this.indexComplete = true,
    this.indexIndexed = 0,
    this.indexTotal = 0,
    this.hashEpoch = 0,
    this.offlineDrives = const [],
    this.totalItems = 0,
    this.sharedLibraryEnabled = false,
    this.sharedLibraryItems = 0,
    this.libraries = const [],
  });

  /// Parses the optional `library` object from `GET /api/v1/photos/backup-devices`.
  factory BackupLibrarySummary.fromJson(Map<String, dynamic> json) {
    final rawOffline = json['offlineDrives'];
    final rawLibraries = json['libraries'];
    return BackupLibrarySummary(
      indexComplete: json['indexComplete'] as bool? ?? true,
      indexIndexed: (json['indexIndexed'] as num?)?.toInt() ?? 0,
      indexTotal: (json['indexTotal'] as num?)?.toInt() ?? 0,
      hashEpoch: (json['hashEpoch'] as num?)?.toInt() ?? 0,
      offlineDrives: [
        if (rawOffline is List)
          for (final serial in rawOffline)
            if (serial is String && serial.isNotEmpty) serial,
      ],
      totalItems: (json['totalItems'] as num?)?.toInt() ?? 0,
      sharedLibraryEnabled: json['sharedLibraryEnabled'] as bool? ?? false,
      sharedLibraryItems: (json['sharedLibraryItems'] as num?)?.toInt() ?? 0,
      libraries: [
        if (rawLibraries is List)
          for (final item in rawLibraries)
            if (item is Map<String, dynamic>)
              BackupLibraryBucket.fromJson(item),
      ],
    );
  }

  /// Whether the Quark's background hash index pass is idle.
  final bool indexComplete;

  /// Photos already hashed in the active or last library index pass.
  final int indexIndexed;

  /// Total photos found by the active or last library index pass.
  final int indexTotal;

  /// Monotonic photo library hash epoch.
  final int hashEpoch;

  /// Target USB drive serials referenced by the account's devices that are
  /// currently unplugged.
  final List<String> offlineDrives;

  /// Total readable indexed items across personal and shared libraries.
  final int totalItems;

  /// Whether the household shared library is enabled and accessible.
  final bool sharedLibraryEnabled;

  /// Indexed items in the household shared library.
  final int sharedLibraryItems;

  /// Server-side libraries and shared albums visible to this account.
  final List<BackupLibraryBucket> libraries;
}
