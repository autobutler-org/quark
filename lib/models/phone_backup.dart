/// Models for phone backup (#4162): the settings, one asset in the phone's
/// photo library, the files it is made of, the ledger of what the Quark
/// already holds, what could not be backed up, how each run went (#4166),
/// and what the phone did when asked to free up space (#4168).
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
    this.enabledAt,
    this.toSharedLibrary = false,
    this.mobileDataAsked = false,
  });

  /// Reads what [toJson] wrote. Anything missing or mistyped takes its
  /// default. Settings stored before the mobile data question was kept
  /// (#5565) count as asked when backup was on or **Wi-Fi only** was already
  /// turned off.
  factory PhoneBackupSettings.fromJson(Map<String, dynamic> json) {
    final enabled = json['enabled'];
    final serial = json['serial'];
    final phoneName = json['phoneName'];
    final wifiOnly = json['wifiOnly'];
    final chargingOnly = json['chargingOnly'];
    final enabledAt = json['enabledAt'];
    final toSharedLibrary = json['toSharedLibrary'];
    final mobileDataAsked = json['mobileDataAsked'];
    return PhoneBackupSettings(
      enabled: enabled is bool && enabled,
      serial: serial is String ? serial : null,
      phoneName: phoneName is String ? phoneName : '',
      wifiOnly: wifiOnly is! bool || wifiOnly,
      chargingOnly: chargingOnly is bool && chargingOnly,
      enabledAt: enabledAt is int
          ? DateTime.fromMillisecondsSinceEpoch(enabledAt)
          : null,
      toSharedLibrary: toSharedLibrary is bool && toSharedLibrary,
      mobileDataAsked: mobileDataAsked is bool
          ? mobileDataAsked
          : enabled == true || wifiOnly == false,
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

  /// When backup was last turned on, null for settings stored before it was
  /// kept (#4166). The seven-day warning counts from here until a run
  /// finishes.
  final DateTime? enabledAt;

  /// Whether new photos go to the household's shared library (#4181), where
  /// everyone in it sees them, rather than to the account's home. Off by
  /// default. The library is on built-in storage, whatever [serial] says.
  final bool toSharedLibrary;

  /// Whether this account has been asked on this phone if backup may use
  /// mobile data (#5565). It is asked once, however it was answered.
  final bool mobileDataAsked;

  /// When a phone that last finished a run at [lastFinishedAt] started
  /// going without a backup: the later of that and when backup was turned on.
  /// Null with backup off, or with neither known.
  DateTime? catchUpFrom(DateTime? lastFinishedAt) {
    if (!enabled) return null;
    return switch ((lastFinishedAt, enabledAt)) {
      (final a?, final b?) => a.isAfter(b) ? a : b,
      (final a, final b) => a ?? b,
    };
  }

  /// A copy with the given fields replaced.
  PhoneBackupSettings copyWith({
    bool? enabled,
    String? serial,
    String? phoneName,
    bool? wifiOnly,
    bool? chargingOnly,
    DateTime? enabledAt,
    bool? toSharedLibrary,
    bool? mobileDataAsked,
  }) => PhoneBackupSettings(
    enabled: enabled ?? this.enabled,
    serial: serial ?? this.serial,
    phoneName: phoneName ?? this.phoneName,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    chargingOnly: chargingOnly ?? this.chargingOnly,
    enabledAt: enabledAt ?? this.enabledAt,
    toSharedLibrary: toSharedLibrary ?? this.toSharedLibrary,
    mobileDataAsked: mobileDataAsked ?? this.mobileDataAsked,
  );

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'serial': ?serial,
    'phoneName': phoneName,
    'wifiOnly': wifiOnly,
    'chargingOnly': chargingOnly,
    'enabledAt': ?enabledAt?.millisecondsSinceEpoch,
    'toSharedLibrary': toSharedLibrary,
    'mobileDataAsked': mobileDataAsked,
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

/// What getting an original that is only in iCloud gave (#5570).
sealed class PhoneBackupDownload {
  const PhoneBackupDownload();
}

/// The original is on the phone, as temporary copies that releasing [files]
/// deletes.
class PhoneBackupDownloaded extends PhoneBackupDownload {
  /// Creates the result.
  const PhoneBackupDownloaded(this.files);

  /// The asset's files, ready to read.
  final PhoneBackupFiles files;
}

/// iCloud did not hand over the original.
class PhoneBackupDownloadFailed extends PhoneBackupDownload {
  /// Creates the result.
  const PhoneBackupDownloadFailed();
}

/// The caller canceled the download.
class PhoneBackupDownloadCanceled extends PhoneBackupDownload {
  /// Creates the result.
  const PhoneBackupDownloadCanceled();
}

/// The phone has too little free space to hold the original.
class PhoneBackupDownloadNoSpace extends PhoneBackupDownload {
  /// Creates the result.
  const PhoneBackupDownloadNoSpace();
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

/// One file recorded by phone backup (#4162). Once confirmed, [removedOnQuark]
/// stays false unless reconciliation finds the hash gone from the Quark.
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
    this.removedOnQuark = false,
    this.created,
  });

  /// Reads what [toJson] wrote, or null when [json] is not an entry.
  static PhoneBackupLedgerEntry? fromJson(Object? json) {
    if (json is! Map<String, dynamic> || json['kind'] != null) return null;
    final assetId = json['id'];
    final part = json['part'];
    final modified = json['modified'];
    final size = json['size'];
    final sha256 = json['sha256'];
    final path = json['path'];
    final serial = json['serial'];
    final dated = json['dated'];
    final removedOnQuark = json['removedOnQuark'];
    final created = json['created'];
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
      removedOnQuark: removedOnQuark is bool && removedOnQuark,
      created: created is int
          ? DateTime.fromMillisecondsSinceEpoch(created)
          : null,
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

  /// Whether reconciliation found that this file's hash is no longer on the
  /// Quark (for example after being trashed or deleted there, #4736). Keeps
  /// status and Free up space accurate without automatically re-uploading it.
  final bool removedOnQuark;

  /// When the photo was taken, null in an entry written before it was kept
  /// (#4166).
  final DateTime? created;

  PhoneBackupLedgerEntry _copyWith({bool? dated, bool? removedOnQuark}) =>
      PhoneBackupLedgerEntry(
        assetId: assetId,
        part: part,
        modified: modified,
        size: size,
        sha256: sha256,
        path: path,
        serial: serial,
        dated: dated ?? this.dated,
        removedOnQuark: removedOnQuark ?? this.removedOnQuark,
        created: created,
      );

  /// This entry with [dated] set.
  PhoneBackupLedgerEntry asDated() => _copyWith(dated: true);

  /// This entry with [removedOnQuark] set to [removed].
  PhoneBackupLedgerEntry withRemovedOnQuark(bool removed) =>
      _copyWith(removedOnQuark: removed);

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
    if (removedOnQuark) 'removedOnQuark': true,
    'created': ?created?.millisecondsSinceEpoch,
  };
}

/// Why a photo or video could not be backed up (#4166). `Errors` words each
/// one for the Phone backup screen.
enum PhoneBackupFailureReason {
  /// The phone could not hand over the file.
  unreadable,

  /// The file has no bytes to send.
  empty,

  /// The file changed on the phone while it was being sent.
  changed,

  /// The Quark's hash of what arrived did not match the phone's, twice.
  mismatch,

  /// The Quark refused the upload.
  refused,

  /// The upload was canceled from the Jobs page.
  canceled,

  /// The Quark kept forgetting the upload session.
  expired,

  /// The original is only in iCloud, which did not hand it over (#5570).
  notDownloaded,
}

/// One photo or video the last attempt could not back up, as the ledger
/// records it (#4166). A later entry for the same asset clears it.
class PhoneBackupFailure {
  /// Creates a failure.
  const PhoneBackupFailure({
    required this.assetId,
    required this.reason,
    required this.at,
    this.name = '',
  });

  /// The stored form's `kind`.
  static const String kind = 'failure';

  /// Reads what [toJson] wrote, or null when [json] is not a failure.
  static PhoneBackupFailure? fromJson(Map<String, dynamic> json) {
    final assetId = json['id'];
    final reason = PhoneBackupFailureReason.values
        .where((value) => value.name == json['reason'])
        .firstOrNull;
    final at = json['at'];
    final name = json['name'];
    if (json['kind'] != kind || assetId is! String || at is! int) return null;
    return PhoneBackupFailure(
      assetId: assetId,
      reason: reason ?? PhoneBackupFailureReason.refused,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      name: name is String ? name : '',
    );
  }

  /// The asset that failed.
  final String assetId;

  /// Why.
  final PhoneBackupFailureReason reason;

  /// When it failed.
  final DateTime at;

  /// The file's name, empty when the phone could not say.
  final String name;

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'kind': kind,
    'id': assetId,
    'reason': reason.name,
    'at': at.millisecondsSinceEpoch,
    'name': name,
  };
}

/// How a run through the whole library ended, as the ledger records it
/// (#4166). A run that retried only some files records none.
class PhoneBackupRun {
  /// Creates a run.
  const PhoneBackupRun({
    required this.at,
    required this.finished,
    this.total = 0,
    this.backedUp = 0,
    this.waitingOnICloud = 0,
  });

  /// The stored form's `kind`.
  static const String kind = 'run';

  /// Reads what [toJson] wrote, or null when [json] is not a run.
  static PhoneBackupRun? fromJson(Map<String, dynamic> json) {
    final at = json['at'];
    int count(String key) => switch (json[key]) {
      final int value => value,
      _ => 0,
    };
    if (json['kind'] != kind || at is! int) return null;
    return PhoneBackupRun(
      at: DateTime.fromMillisecondsSinceEpoch(at),
      finished: json['finished'] == true,
      total: count('total'),
      backedUp: count('backedUp'),
      waitingOnICloud: count('waitingOnICloud'),
    );
  }

  /// When the run ended.
  final DateTime at;

  /// Whether it got through the whole library, rather than stopping for
  /// Wi-Fi or an unreachable Quark.
  final bool finished;

  /// Photos and videos in the library.
  final int total;

  /// How many of them the Quark held when the run ended.
  final int backedUp;

  /// How many were left because the original is only in iCloud.
  final int waitingOnICloud;

  /// The stored form.
  Map<String, dynamic> toJson() => {
    'kind': kind,
    'at': at.millisecondsSinceEpoch,
    'finished': finished,
    'total': total,
    'backedUp': backedUp,
    'waitingOnICloud': waitingOnICloud,
  };
}

/// Where one photo or video that is not on the Quark yet stands (#4452).
enum PhoneBackupItemState {
  /// Nothing is being done with it now; the next run backs it up.
  waiting,

  /// A run, or the phone's background uploader, is sending it now.
  uploading,

  /// Its original is only in iCloud, and a run has to download it first
  /// (iOS).
  waitingOnICloud,

  /// Was backed up before, then deleted or trashed on the Quark (#4736).
  removedFromQuark,

  /// The last attempt at it failed, for the reason its failure records.
  failed,
}

/// One photo or video in the phone's library that the ledger does not hold
/// (#4452), with where it stands.
class PhoneBackupPending {
  /// Creates a pending item.
  const PhoneBackupPending({
    required this.asset,
    required this.state,
    this.failure,
  });

  /// The photo or video.
  final PhoneBackupAsset asset;

  /// Where it stands.
  final PhoneBackupItemState state;

  /// Why the last attempt at it failed, null when none has. Set whenever
  /// [state] is [PhoneBackupItemState.failed].
  final PhoneBackupFailure? failure;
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
    this.gettingFromICloud = 0,
    this.isLowOnSpace = false,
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

  /// How many the last run left because the original is only in iCloud.
  final int waitingOnICloud;

  /// How many originals the run going now still has to get from iCloud
  /// (#5570), 0 while it is doing anything else.
  final int gettingFromICloud;

  /// Whether the last run stopped getting originals from iCloud because the
  /// phone is low on space.
  final bool isLowOnSpace;

  /// When the last run ended, null while none has.
  final DateTime? finishedAt;
}
