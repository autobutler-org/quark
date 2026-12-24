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

  /// Wire string sent to and read from `/api/v0/photos/backup-devices`.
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

/// Answer from `POST /api/v0/photos/known-hashes` (#3701): which asked SHA-256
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

/// Account-level library index and offline-drive summary returned alongside
/// `GET /api/v0/photos/backup-devices` (#3701).
class BackupLibrarySummary {
  /// Creates a library summary.
  const BackupLibrarySummary({
    this.indexComplete = true,
    this.hashEpoch = 0,
    this.offlineDrives = const [],
  });

  /// Parses the optional `library` object from `GET /api/v0/photos/backup-devices`.
  factory BackupLibrarySummary.fromJson(Map<String, dynamic> json) {
    final rawOffline = json['offlineDrives'];
    return BackupLibrarySummary(
      indexComplete: json['indexComplete'] as bool? ?? true,
      hashEpoch: (json['hashEpoch'] as num?)?.toInt() ?? 0,
      offlineDrives: [
        if (rawOffline is List)
          for (final serial in rawOffline)
            if (serial is String && serial.isNotEmpty) serial,
      ],
    );
  }

  /// Whether the Quark's background hash index pass is idle.
  final bool indexComplete;

  /// Monotonic photo library hash epoch.
  final int hashEpoch;

  /// Target USB drive serials referenced by the account's devices that are
  /// currently unplugged.
  final List<String> offlineDrives;
}
