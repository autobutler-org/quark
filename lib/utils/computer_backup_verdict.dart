import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/utils/backup_status_verdict.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What most needs saying about this computer's folder backup (#5579), in the
/// order the Quark decides it for the account's other devices
/// (`internal/computers`). It cannot be offline to itself.
ComputerBackupState computerBackupStateOf(
  ComputerBackupReport report, {
  required DateTime now,
  bool isDriveOnline = true,
}) {
  final finished = report.lastFinishedAt;
  if (!report.backupEnabled || report.folders == 0) {
    return ComputerBackupState.off;
  }
  if (!isDriveOnline) return ComputerBackupState.driveOffline;
  if (report.foldersMissing + report.foldersUnreadable > 0) {
    return ComputerBackupState.folderMissing;
  }
  if (report.filesFailed > 0) return ComputerBackupState.failed;
  if (finished == null) return ComputerBackupState.filesLeft;
  if (now.difference(finished) > ComputerBackupConfig.stalledAfter) {
    return ComputerBackupState.stalled;
  }
  return report.filesLeft > 0
      ? ComputerBackupState.filesLeft
      : ComputerBackupState.upToDate;
}

/// How a computer's folder backup is doing, in the words phone backup uses
/// (#3701).
///
/// Says files are safe only for [ComputerBackupState.upToDate], and "All" only
/// when nothing was left out that the person may not expect. [isCurrent] is
/// false on this computer while what is known comes from an earlier look:
/// before the folders were read, or while the Quark is out of reach.
BackupStatusVerdict computerBackupVerdict({
  required ComputerBackupReport report,
  required ComputerBackupState state,
  required DateTime now,
  bool isThisDevice = false,
  bool isCurrent = true,
  DateTime? reportedAt,
}) {
  final name = report.name;
  final safe = report.filesBackedUp;
  final finished = report.lastFinishedAt;
  final facts = <String>[
    if (finished != null)
      'Last backed up ${PhoneBackupText.ago(finished, now: now)}',
    if (reportedAt != null)
      'Last heard from ${PhoneBackupText.ago(reportedAt, now: now)}, on '
          '${shortBackupDate(reportedAt.toLocal())}',
    if (report.filesDeletedOnQuark > 0)
      ComputerBackupText.deletedOnQuark(report.filesDeletedOnQuark),
    ...ComputerBackupText.skipped(report.skipped),
  ];
  final onQuark =
      '${ComputerBackupText.files(safe)} ${_isAre(safe)} on your '
      'Quark.';

  BackupStatusVerdict say(
    BackupStatusTone tone,
    String headline, {
    String? detail,
    bool canRetryAll = false,
  }) => BackupStatusVerdict(
    tone: tone,
    headline: headline,
    detail: detail,
    facts: facts,
    canRetryAll: canRetryAll,
  );

  switch (state) {
    case ComputerBackupState.off:
      final isOn = report.backupEnabled;
      return say(
        BackupStatusTone.neutral,
        isThisDevice
            ? (isOn ? 'No folders are backed up' : 'Folder backup is off')
            : (isOn
                  ? '$name: no folders are backed up'
                  : '$name: backup is off'),
        detail: isOn
            ? 'Add a folder to back it up.'
            : 'New files are not copied. What was copied before stays on '
                  'your Quark.',
      );
    case ComputerBackupState.driveOffline:
      return say(
        BackupStatusTone.warning,
        isThisDevice
            ? 'Waiting for the storage device to be plugged in'
            : '$name is waiting for its storage device',
        detail:
            'Plug the drive into your Quark to go on backing up. Files '
            'already copied to it stay on the drive.',
      );
    case ComputerBackupState.folderMissing:
      final missing = report.foldersMissing;
      final unreadable = report.foldersUnreadable;
      final all = missing + unreadable;
      final headline = "${ComputerBackupText.folders(all)} couldn't be checked";
      return say(
        BackupStatusTone.warning,
        isThisDevice ? headline : '$name: $headline',
        detail: [
          if (missing > 0)
            "${ComputerBackupText.folders(missing)} can't be found. If "
                '${missing == 1 ? 'it is' : 'they are'} on a drive, plug the '
                'drive in.',
          if (unreadable > 0)
            "Quark isn't allowed to open "
                '${ComputerBackupText.folders(unreadable)}.',
        ].join(' '),
      );
    case ComputerBackupState.failed:
      final headline =
          "${ComputerBackupText.count(report.filesFailed)} couldn't be backed "
          'up';
      return say(
        BackupStatusTone.error,
        isThisDevice ? headline : '$name: $headline',
        detail: onQuark,
        canRetryAll: isThisDevice,
      );
    case ComputerBackupState.stalled:
      final who = isThisDevice ? 'This computer' : name;
      return say(
        BackupStatusTone.warning,
        finished == null
            ? "$who hasn't finished a backup yet"
            : "$who hasn't backed up in ${_days(now.difference(finished))}",
        detail: isThisDevice
            ? 'Choose Back up now to catch up.'
            : 'Open Quark on $name to catch up.',
      );
    case ComputerBackupState.offline:
      return say(
        BackupStatusTone.warning,
        reportedAt == null
            ? "$name hasn't checked in"
            : "$name hasn't checked in for "
                  '${_days(now.difference(reportedAt))}',
        detail:
            'Anything new on it since then may not be on your Quark. Open '
            'Quark on $name to back up.',
      );
    case ComputerBackupState.filesLeft:
      final left = report.filesLeft;
      final total = safe + left + report.filesDeletedOnQuark;
      final headline = left == 0
          ? "The first backup hasn't finished yet"
          : '${ComputerBackupText.count(left)} not yet on your Quark';
      return say(
        BackupStatusTone.warning,
        isThisDevice || left == 0
            ? (isThisDevice ? headline : "$name hasn't finished a backup yet")
            : '$name: $headline',
        detail: total == 0
            ? null
            : '${ComputerBackupText.count(safe)} of '
                  '${ComputerBackupText.files(total)} ${_isAre(safe)} on your '
                  'Quark.',
      );
    case ComputerBackupState.upToDate:
      break;
    case ComputerBackupState.unknown:
      return say(
        BackupStatusTone.neutral,
        "Can't tell how the backup of $name is doing",
        detail:
            'Your Quark is newer than this app. Update the app to see how it '
            'is doing.',
      );
  }

  if (!isCurrent) {
    return say(
      BackupStatusTone.neutral,
      '${ComputerBackupText.files(safe)} ${_wasWere(safe)} safe '
      '${finished == null ? 'when last checked' : 'as of ${PhoneBackupText.ago(finished, now: now)}'}',
      detail: "Showing this computer's last check.",
    );
  }
  final deleted = report.filesDeletedOnQuark;
  final notCopied = ComputerBackupText.unexpectedlySkipped(report.skipped);
  final prefix = isThisDevice ? '' : '$name: ';
  if (safe + deleted + notCopied == 0) {
    return say(
      BackupStatusTone.info,
      isThisDevice
          ? 'There are no files to back up in these folders'
          : '$name: no files to back up',
    );
  }
  if (deleted + notCopied > 0) {
    // Only the first part says what is counted.
    String some(int n, {bool isFirst = false}) =>
        isFirst ? ComputerBackupText.files(n) : ComputerBackupText.count(n);
    final parts = [
      if (safe > 0)
        '${some(safe, isFirst: true)} '
            '${isThisDevice ? _isAre(safe) : _wasWere(safe)} safe',
      if (notCopied > 0) '${some(notCopied, isFirst: safe == 0)} not copied',
      if (deleted > 0)
        '${some(deleted, isFirst: safe + notCopied == 0)} deleted on your '
            'Quark',
    ];
    return say(BackupStatusTone.info, '$prefix${parts.join(' · ')}');
  }
  return say(
    BackupStatusTone.safe,
    safe == 1
        ? (isThisDevice
              ? 'The 1 file in these folders is safe'
              : '${prefix}its 1 file was safe')
        : isThisDevice
        ? 'All ${ComputerBackupText.files(safe)} in these folders are safe'
        : '${prefix}all ${ComputerBackupText.files(safe)} were safe',
  );
}

String _isAre(int n) => n == 1 ? 'is' : 'are';

String _wasWere(int n) => n == 1 ? 'was' : 'were';

String _days(Duration time) =>
    time.inDays <= 1 ? '1 day' : '${time.inDays} days';
