import 'package:quark/models/backup_status.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/photo_backup_status.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Plain-English status verdict for a single phone or computer (#3701).
class BackupStatusVerdict {
  /// Creates a verdict.
  const BackupStatusVerdict({
    required this.tone,
    required this.headline,
    this.detail,
    this.pendingLabel,
    this.bannerText,
    this.facts = const [],
    this.canBackUpNow = false,
    this.canRetryAll = false,
    this.canChangeAccess = false,
  });

  /// Visual tone matching the highest-priority condition that applies.
  final BackupStatusTone tone;

  /// Primary sentence shown on the device card, e.g.
  /// `"All 4,212 photos on this phone are safe"` or
  /// `"38 not yet on your Quark"`.
  final String headline;

  /// Secondary plain-English explanation underneath [headline].
  final String? detail;

  /// Compact pending chip label when items are not yet safe, e.g.
  /// `"38 not yet"`.
  final String? pendingLabel;

  /// Compact one-line banner wording for the top of Photos on this phone.
  final String? bannerText;

  /// Supporting fact lines shown below [detail].
  final List<String> facts;

  /// Whether **Back up now** applies on this phone.
  final bool canBackUpNow;

  /// Whether **Retry all** applies on this phone.
  final bool canRetryAll;

  /// Whether **Change which photos** applies on this phone.
  final bool canChangeAccess;
}

/// Evaluates the 13-priority honesty decision table from
/// `docs/design/phone-backup-status.md` (#3701) for one device at [now].
///
/// Never over-claims: limited access, offline checks, unplugged USB drives,
/// iCloud-only originals, remote deletions, and browsers that cannot read a
/// computer's library each state the exact boundary of what Quark knows.
BackupStatusVerdict photoBackupDeviceVerdict({
  required String name,
  required bool isThisDevice,
  required DateTime now,
  BackupLibraryAccess? access,
  bool backupEnabled = false,
  bool targetDriveOnline = true,
  String? targetDriveName,
  bool isUploading = false,
  int photoCount = 0,
  int? libraryCount,
  int? safeCount,
  int? pendingCount,
  int failedCount = 0,
  int waitingICloudCount = 0,
  int removedOnQuarkCount = 0,
  int deletedSinceReport = 0,
  DateTime? lastUploadAt,
  DateTime? lastFinishedAt,
  DateTime? libraryNewestAt,
  DateTime? newestSafeAt,
  DateTime? checkedAt,
  bool isQuarkUnverified = false,
}) {
  final driveLabel = (targetDriveName != null && targetDriveName.isNotEmpty)
      ? targetDriveName
      : 'its storage device';
  final facts = <String>[
    if (lastFinishedAt != null)
      'Last backed up ${PhoneBackupText.ago(lastFinishedAt, now: now)}',
    if (lastFinishedAt == null && lastUploadAt != null)
      'Last copied ${PhoneBackupText.ago(lastUploadAt, now: now)}',
    if (!isThisDevice && checkedAt != null)
      'Checked ${PhoneBackupText.ago(checkedAt, now: now)}',
    if (newestSafeAt != null) 'Newest safe photo: ${_shortDate(newestSafeAt)}',
    if (safeCount != null &&
        safeCount > 0 &&
        access != BackupLibraryAccess.unsupported)
      '${_photosAndVideos(safeCount)} on this phone ${_areIs(safeCount)} safe',
    if (photoCount > 0 &&
        (access == BackupLibraryAccess.unsupported || safeCount == null))
      '${_photos(photoCount)} from this device ${_areIs(photoCount)} on your Quark',
  ];

  // 1. Photo access denied.
  if (access == BackupLibraryAccess.denied) {
    return BackupStatusVerdict(
      tone: BackupStatusTone.warning,
      headline: isThisDevice
          ? "Quark can't see this phone's photos"
          : "$name hasn't allowed photo access",
      detail:
          "Allow photo access in this phone's settings to check and back them "
          'up.',
      bannerText: isThisDevice ? "Quark can't see this phone's photos" : null,
      facts: facts,
    );
  }

  // 2. Target USB drive unplugged.
  if (!targetDriveOnline) {
    return BackupStatusVerdict(
      tone: BackupStatusTone.warning,
      headline: isThisDevice
          ? 'Waiting for $driveLabel to be plugged in'
          : '$name is waiting for $driveLabel',
      detail:
          'Plug in $driveLabel to finish checking and backing up. Photos '
          'already copied to it stay safe on the drive.',
      bannerText: isThisDevice
          ? 'Waiting for $driveLabel to be plugged in'
          : null,
      facts: facts,
    );
  }

  // 3. Actively uploading (this phone).
  if (isThisDevice && isUploading) {
    final total = libraryCount ?? ((safeCount ?? 0) + (pendingCount ?? 0));
    final backed = safeCount ?? 0;
    final left = pendingCount ?? (total > backed ? total - backed : 0);
    final headline = total > 0
        ? 'Backing up ${PhoneBackupText.count(backed)} of '
              '${PhoneBackupText.count(total)}'
        : 'Checking the photos on this phone';
    return BackupStatusVerdict(
      tone: BackupStatusTone.progress,
      headline: headline,
      detail: left > 0 ? '${PhoneBackupText.count(left)} left' : null,
      bannerText: headline,
      facts: facts,
    );
  }

  // 4. Failed items.
  if (failedCount > 0) {
    final safe = safeCount ?? photoCount;
    return BackupStatusVerdict(
      tone: BackupStatusTone.error,
      headline: isThisDevice
          ? "${PhoneBackupText.count(failedCount)} couldn't be backed up"
          : "$name: ${PhoneBackupText.count(failedCount)} couldn't be backed up",
      detail: '${_photos(safe)} ${_areIs(safe)} safe.',
      bannerText: isThisDevice
          ? "${PhoneBackupText.count(failedCount)} couldn't be backed up"
          : null,
      facts: facts,
      canRetryAll: isThisDevice && backupEnabled,
    );
  }

  // 5. Remote deletions on the Quark since the other phone last checked in.
  if (!isThisDevice && deletedSinceReport > 0) {
    final checkedNote = checkedAt == null
        ? ''
        : 'Checked ${PhoneBackupText.ago(checkedAt, now: now)}. ';
    return BackupStatusVerdict(
      tone: BackupStatusTone.warning,
      headline:
          '${_photos(deletedSinceReport)} from $name '
          '${_wereWas(deletedSinceReport)} deleted on your Quark',
      detail: '${checkedNote}Open Quark on $name to check what\'s left.',
      facts: facts,
    );
  }

  // 6. Pending or removed-on-Quark items.
  final notYet = (pendingCount != null && pendingCount > 0)
      ? pendingCount
      : removedOnQuarkCount;
  if (notYet > 0) {
    final safe = safeCount ?? 0;
    final total = libraryCount ?? (safe + notYet);
    final detailParts = <String>[
      if (total > 0)
        '${PhoneBackupText.count(safe)} of ${PhoneBackupText.count(total)} '
            'photos on this phone are safe.',
      if (removedOnQuarkCount > 0)
        '${PhoneBackupText.count(removedOnQuarkCount)} deleted on your Quark.',
    ];
    final chip = '${PhoneBackupText.count(notYet)} not yet';
    return BackupStatusVerdict(
      tone: BackupStatusTone.warning,
      headline: isThisDevice
          ? '${PhoneBackupText.count(notYet)} not yet on your Quark'
          : '$name: ${PhoneBackupText.count(notYet)} not yet on your Quark',
      detail: detailParts.isEmpty ? null : detailParts.join(' '),
      pendingLabel: chip,
      bannerText: isThisDevice ? chip : null,
      facts: facts,
      canBackUpNow: isThisDevice && backupEnabled,
    );
  }

  // 7. iCloud-only items remaining after all local items are safe.
  if (waitingICloudCount > 0) {
    final safe = safeCount ?? photoCount;
    return BackupStatusVerdict(
      tone: BackupStatusTone.info,
      headline: isThisDevice
          ? '${_photos(safe)} on this phone ${_areIs(safe)} safe · '
                '${PhoneBackupText.count(waitingICloudCount)} '
                '${_areIs(waitingICloudCount)} only in iCloud'
          : '$name: ${_photos(waitingICloudCount)} '
                '${_areIs(waitingICloudCount)} only in iCloud',
      detail: 'Download them in Apple Photos to copy them to your Quark.',
      bannerText: isThisDevice
          ? '${_photos(safe)} safe · '
                '${PhoneBackupText.count(waitingICloudCount)} in iCloud'
          : null,
      facts: facts,
    );
  }

  // 8. Stale: enabled and no finished run or check-in within 7 days.
  final latestActivity = lastFinishedAt ?? checkedAt ?? lastUploadAt;
  if (backupEnabled &&
      latestActivity != null &&
      now.difference(latestActivity) > PhoneBackupConfig.catchUpAfter) {
    final days = now.difference(latestActivity).inDays;
    return BackupStatusVerdict(
      tone: BackupStatusTone.warning,
      headline: isThisDevice
          ? "This phone hasn't backed up in $days days"
          : "$name hasn't checked in for $days days",
      detail: 'Open Quark on Wi-Fi to catch up.',
      bannerText: isThisDevice
          ? "This phone hasn't backed up in $days days"
          : null,
      facts: facts,
      canBackUpNow: isThisDevice,
    );
  }

  // 9. Limited photo access (honest boundary).
  if (access == BackupLibraryAccess.limited) {
    final safe = safeCount ?? libraryCount ?? 0;
    final headline = safe == 0
        ? (isThisDevice
              ? 'No shared photos on this phone yet'
              : '$name: no shared photos yet')
        : (isThisDevice
              ? 'All ${PhoneBackupText.count(safe)} ${_photoWord(safe)} '
                    'you shared with Quark ${_areIs(safe)} safe'
              : '$name: ${PhoneBackupText.count(safe)} shared '
                    '${_photoWord(safe)} ${_wereWas(safe)} safe');
    return BackupStatusVerdict(
      tone: BackupStatusTone.info,
      headline: headline,
      detail:
          'Quark can only see the photos you picked. Other photos on this '
          'phone may not be on your Quark.',
      bannerText: isThisDevice
          ? (safe == 0
                ? 'No shared photos yet'
                : 'All ${PhoneBackupText.count(safe)} ${_photoWord(safe)} '
                      'you shared are safe')
          : null,
      facts: facts,
      canChangeAccess: isThisDevice,
    );
  }

  // 10. Unsupported library access (web / desktop browser).
  if (access == BackupLibraryAccess.unsupported) {
    final copiedNote = lastUploadAt == null
        ? ''
        : 'Last copied ${_shortDate(lastUploadAt)}. ';
    return BackupStatusVerdict(
      tone: BackupStatusTone.neutral,
      headline: isThisDevice
          ? '${_photos(photoCount)} copied from this browser'
          : '$name: ${_photos(photoCount)} copied',
      detail:
          '${copiedNote}A browser can\'t check what else is on this computer.',
      facts: facts,
    );
  }

  // 11. Backup is off and nothing safe recorded.
  if (!backupEnabled && (safeCount ?? 0) == 0 && photoCount == 0) {
    return BackupStatusVerdict(
      tone: BackupStatusTone.neutral,
      headline: isThisDevice ? 'Phone backup is off' : '$name: backup is off',
      detail:
          "Turn on Phone backup in Settings to copy this phone's photos to "
          'your Quark.',
      facts: facts,
    );
  }

  // 12. Offline check on this phone (cannot reach Quark right now).
  if (isThisDevice && isQuarkUnverified) {
    final safe = safeCount ?? photoCount;
    final when = PhoneBackupText.ago(lastFinishedAt ?? checkedAt, now: now);
    return BackupStatusVerdict(
      tone: BackupStatusTone.neutral,
      headline: '${_photos(safe)} ${_wereWas(safe)} safe as of $when',
      detail:
          "Couldn't reach your Quark just now. Showing this phone's last "
          'check.',
      bannerText: '${_photos(safe)} safe as of $when · Offline',
      facts: facts,
    );
  }

  // 13. Full access, verified, 0 pending, 0 iCloud.
  if (access == BackupLibraryAccess.full || safeCount != null) {
    final safe = safeCount ?? libraryCount ?? 0;
    if (safe == 0 && (libraryCount ?? 0) == 0) {
      return BackupStatusVerdict(
        tone: BackupStatusTone.safe,
        headline: isThisDevice
            ? 'No photos on this phone yet'
            : '$name: no photos yet',
        bannerText: isThisDevice ? 'No photos on this phone yet' : null,
        facts: facts,
      );
    }
    final thisHeadline =
        'All ${PhoneBackupText.count(safe)} ${_photoWord(safe)} on this '
        'phone ${_areIs(safe)} safe';
    final ago = lastFinishedAt != null
        ? PhoneBackupText.ago(lastFinishedAt, now: now)
        : null;
    return BackupStatusVerdict(
      tone: BackupStatusTone.safe,
      headline: isThisDevice
          ? thisHeadline
          : '$name: all ${PhoneBackupText.count(safe)} ${_photoWord(safe)} '
                '${_wereWas(safe)} safe',
      detail: ago == null ? null : 'Last backed up $ago.',
      bannerText: isThisDevice
          ? (ago == null ? thisHeadline : '$thisHeadline · $ago')
          : null,
      facts: facts,
    );
  }

  // Legacy fallback for devices that have not yet published a hash-verified
  // snapshot (only legacy library count / newestAt / lastUploadAt).
  return _legacyVerdict(
    name: name,
    isThisDevice: isThisDevice,
    now: now,
    photoCount: photoCount,
    libraryCount: libraryCount,
    lastUploadAt: lastUploadAt,
    libraryNewestAt: libraryNewestAt,
    checkedAt: checkedAt,
    facts: facts,
  );
}

/// Builds a [BackupStatusDeviceItem] from a server-reported [PhotoBackupDevice].
BackupStatusDeviceItem backupStatusItemFromDevice(
  PhotoBackupDevice device, {
  required bool isThisDevice,
  required DateTime now,
}) {
  final name = device.label.isNotEmpty
      ? device.label
      : photoBackupDeviceName(device.platform);
  final library = device.library;
  final effectiveAccess =
      library?.access ??
      (device.platform == 'web' ||
              device.platform == 'linux' ||
              device.platform == 'macos' ||
              device.platform == 'windows'
          ? BackupLibraryAccess.unsupported
          : null);
  final verdict = photoBackupDeviceVerdict(
    name: name,
    isThisDevice: isThisDevice,
    now: now,
    access: effectiveAccess,
    backupEnabled: device.backupEnabled,
    targetDriveOnline: device.targetDriveOnline,
    targetDriveName: device.targetSerial.isEmpty ? null : device.targetSerial,
    photoCount: device.photoCount,
    libraryCount: library?.count,
    safeCount: library?.safeCount,
    pendingCount: library?.pendingCount,
    failedCount: library?.failedCount ?? 0,
    waitingICloudCount: library?.waitingICloudCount ?? 0,
    removedOnQuarkCount: library?.removedOnQuarkCount ?? 0,
    deletedSinceReport: device.deletedSinceReport,
    lastUploadAt: device.lastUploadAt?.toLocal(),
    lastFinishedAt: device.lastFinishedAt?.toLocal(),
    libraryNewestAt: library?.newestAt,
    newestSafeAt: library?.newestSafeAt ?? device.newestTakenAt?.toUtc(),
    checkedAt: library?.checkedAt?.toLocal(),
  );
  return BackupStatusDeviceItem(
    id: device.id,
    name: name,
    headline: verdict.headline,
    tone: verdict.tone,
    isThisDevice: isThisDevice,
    detail: verdict.detail,
    pendingLabel: verdict.pendingLabel,
    facts: verdict.facts,
    canBackUpNow: verdict.canBackUpNow,
    canRetryAll: verdict.canRetryAll,
    canChangeAccess: verdict.canChangeAccess,
  );
}

BackupStatusVerdict _legacyVerdict({
  required String name,
  required bool isThisDevice,
  required DateTime now,
  required int photoCount,
  required int? libraryCount,
  required DateTime? lastUploadAt,
  required DateTime? libraryNewestAt,
  required DateTime? checkedAt,
  required List<String> facts,
}) {
  bool old(DateTime at) => now.difference(at) > PhoneBackupConfig.catchUpAfter;
  final empty = libraryCount == 0;
  if (checkedAt != null &&
      !old(checkedAt) &&
      (empty || libraryNewestAt != null)) {
    final newerOnDevice =
        !empty &&
        (lastUploadAt == null || libraryNewestAt!.isAfter(lastUploadAt));
    if (newerOnDevice) {
      return BackupStatusVerdict(
        tone: BackupStatusTone.warning,
        headline: isThisDevice
            ? (lastUploadAt == null
                  ? "This device's photos are not yet on your Quark"
                  : 'This device has newer photos not yet on your Quark')
            : '$name has newer photos not yet on your Quark',
        detail: 'Open Quark on this device to check and copy them.',
        facts: facts,
      );
    }
    return BackupStatusVerdict(
      tone: BackupStatusTone.safe,
      headline: isThisDevice
          ? 'Nothing new on this device since the last copy'
          : '$name: nothing new since the last copy',
      detail: 'Older photos you chose not to upload are not counted.',
      facts: facts,
    );
  }
  if (lastUploadAt == null || old(lastUploadAt)) {
    return BackupStatusVerdict(
      tone: BackupStatusTone.warning,
      headline: lastUploadAt == null
          ? (isThisDevice
                ? 'No photos have been copied from this device'
                : '$name: no photos copied yet')
          : (isThisDevice
                ? 'No photos copied from this device since '
                      '${_shortDate(lastUploadAt)}'
                : '$name: no photos copied since ${_shortDate(lastUploadAt)}'),
      detail: 'Open Photos on this device to check and back them up.',
      facts: facts,
    );
  }
  return BackupStatusVerdict(
    tone: BackupStatusTone.neutral,
    headline: isThisDevice
        ? "Can't check this device's photo library"
        : "$name: can't check its photo library",
    detail:
        'Your Quark can only see what was copied to it. This device does not '
        'say what else it holds.',
    facts: facts,
  );
}

String _photoWord(int count) => count == 1 ? 'photo' : 'photos';

String _photos(int count) =>
    '${PhoneBackupText.count(count)} ${_photoWord(count)}';

String _photosAndVideos(int count) => count == 1
    ? '1 photo or video'
    : '${PhoneBackupText.count(count)} photos and videos';

String _areIs(int count) => count == 1 ? 'is' : 'are';

String _wereWas(int count) => count == 1 ? 'was' : 'were';

const List<String> _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _shortDate(DateTime date) =>
    '${_months[date.month - 1]} ${date.day}, ${date.year}';
