/// What a backup drive is to a replacement Quark, as
/// `GET /setup/backup-drives` reports it in `kind`.
enum DriveRestoreDriveKind {
  /// The drive has a Backup Key slot and can bring a Quark back.
  restorable,

  /// The drive was written before Backup Keys: only its own Quark opens it.
  noBackupKey,

  /// The drive holds a folder backup from before encrypted backups.
  legacy,
}

/// A backup drive a Quark with no account found plugged in.
///
/// Everything here is read from the drive without its key, so it is a hint
/// for the welcome screen and nothing more.
class DriveRestoreDrive {
  /// Creates a drive.
  const DriveRestoreDrive({
    required this.serial,
    required this.name,
    required this.kind,
    this.lastBackupAt,
  });

  /// Reads one entry of `drives`.
  factory DriveRestoreDrive.fromJson(Map<String, dynamic> json) {
    final at = json['lastBackupAt'];
    return DriveRestoreDrive(
      serial: json['serial'] as String? ?? '',
      name: json['name'] as String? ?? '',
      kind: switch (json['kind']) {
        'restorable' => DriveRestoreDriveKind.restorable,
        'no-backup-key' => DriveRestoreDriveKind.noBackupKey,
        _ => DriveRestoreDriveKind.legacy,
      },
      lastBackupAt: at is String ? DateTime.tryParse(at)?.toLocal() : null,
    );
  }

  /// The drive's serial, which every later request names it by.
  final String serial;

  /// The drive's name.
  final String name;

  /// What the drive can do for this Quark.
  final DriveRestoreDriveKind kind;

  /// When the drive says it was last backed up onto, in local time.
  final DateTime? lastBackupAt;
}

/// One drive a backup holds, and where its files will go.
class DriveRestoreFolder {
  /// Creates a folder.
  const DriveRestoreFolder({
    required this.name,
    required this.sizeBytes,
    required this.attached,
  });

  /// Reads one entry of `folders`.
  factory DriveRestoreFolder.fromJson(Map<String, dynamic> json) =>
      DriveRestoreFolder(
        name: json['name'] as String? ?? json['folder'] as String? ?? '',
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
        attached: json['attached'] as bool? ?? false,
      );

  /// The drive's name when the backup was made.
  final String name;

  /// The size of its files.
  final int sizeBytes;

  /// Whether that drive is plugged into this Quark.
  final bool attached;
}

/// What a backup would bring back, read from inside the drive once the
/// Backup Key opened it. Nothing has been written when the app holds one.
class DriveRestoreSummary {
  /// Creates a summary.
  const DriveRestoreSummary({
    required this.driveName,
    required this.run,
    required this.backupAt,
    required this.accounts,
    required this.admins,
    required this.folders,
    required this.restoreBytes,
    this.runs = const [],
  });

  /// Reads the answer of `POST /setup/backup-drives/inspect`.
  factory DriveRestoreSummary.fromJson(Map<String, dynamic> json) =>
      DriveRestoreSummary(
        driveName: json['driveName'] as String? ?? '',
        run: json['run'] as String? ?? '',
        backupAt: _time(json['backupAt']),
        accounts: (json['accounts'] as num?)?.toInt() ?? 0,
        admins: [
          for (final name in json['admins'] as List? ?? const [])
            if (name is String) name,
        ],
        folders: [
          for (final folder in json['folders'] as List? ?? const [])
            if (folder is Map<String, dynamic>)
              DriveRestoreFolder.fromJson(folder),
        ],
        restoreBytes: (json['restoreBytes'] as num?)?.toInt() ?? 0,
        runs: [
          for (final run in json['runs'] as List? ?? const [])
            if (run is Map<String, dynamic>) DriveRestoreRun.fromJson(run),
        ],
      );

  /// The backup drive's name.
  final String driveName;

  /// The backup that will be restored, as the Quark names it.
  final String run;

  /// When that backup was made, in local time. Null when it does not say.
  final DateTime? backupAt;

  /// How many accounts come back.
  final int accounts;

  /// The usernames of the admins among them.
  final List<String> admins;

  /// The drives the backup holds.
  final List<DriveRestoreFolder> folders;

  /// The size of the files that will be copied.
  final int restoreBytes;

  /// Every backup on the drive, newest first.
  final List<DriveRestoreRun> runs;

  /// Whether the backup holds files of a drive that is not plugged in.
  bool get hasMissingDrives => folders.any((f) => !f.attached);

  /// The combined size of the drives that are not plugged in.
  int get missingDriveBytes =>
      folders.where((f) => !f.attached).fold(0, (sum, f) => sum + f.sizeBytes);

  /// A copy of this summary with [restoreBytes] replaced.
  DriveRestoreSummary withRestoreBytes(int restoreBytes) => DriveRestoreSummary(
    driveName: driveName,
    run: run,
    backupAt: backupAt,
    accounts: accounts,
    admins: admins,
    folders: folders,
    restoreBytes: restoreBytes,
    runs: runs,
  );
}

/// One backup on a drive.
class DriveRestoreRun {
  /// Creates a run.
  const DriveRestoreRun({required this.run, this.completedAt});

  /// Reads one entry of `runs` or `earlierRuns`.
  factory DriveRestoreRun.fromJson(Map<String, dynamic> json) =>
      DriveRestoreRun(
        run: json['run'] as String? ?? '',
        completedAt: _time(json['completedAt']),
      );

  /// The backup's name, which a request picks it by.
  final String run;

  /// When it finished, in local time.
  final DateTime? completedAt;
}

/// How the copy of a restored Quark's files is going.
enum DriveRestorePhase {
  /// Files are being copied from the backup drive.
  copying,

  /// The copy stopped, usually because the drive was unplugged.
  interrupted,

  /// Every file is back.
  done,
}

/// The restore a Quark came back from, as `GET /storage/drive-restore`
/// reports it.
class DriveRestoreStatus {
  /// Creates a status.
  const DriveRestoreStatus({
    required this.restored,
    this.phase = DriveRestorePhase.copying,
    this.driveName = '',
    this.progress = 0,
    this.jobId = '',
    this.filesRestored = 0,
    this.leftOut = const [],
    this.checklistDone = const [],
    this.checklistDismissed = false,
  });

  /// Reads the Quark's answer.
  factory DriveRestoreStatus.fromJson(Map<String, dynamic> json) =>
      DriveRestoreStatus(
        restored: json['restored'] as bool? ?? false,
        phase: switch (json['phase']) {
          'done' => DriveRestorePhase.done,
          'interrupted' => DriveRestorePhase.interrupted,
          _ => DriveRestorePhase.copying,
        },
        driveName: json['driveName'] as String? ?? '',
        progress: (json['progress'] as num?)?.toDouble() ?? 0,
        jobId: json['jobId'] as String? ?? '',
        filesRestored: (json['filesRestored'] as num?)?.toInt() ?? 0,
        leftOut: [
          for (final name in json['leftOut'] as List? ?? const [])
            if (name is String) name,
        ],
        checklistDone: [
          for (final item in json['checklistDone'] as List? ?? const [])
            if (item is String) item,
        ],
        checklistDismissed: json['checklistDismissed'] as bool? ?? false,
      );

  /// False on a Quark that was set up new, or whose finished restore was
  /// dismissed. Nothing else is meaningful then unless [checklistDismissed]
  /// is true.
  final bool restored;

  /// Where the copy is.
  final DriveRestorePhase phase;

  /// The backup drive's name.
  final String driveName;

  /// How much of the files is copied, 0 to 1.
  final double progress;

  /// The copy's job, for retrying one that was interrupted.
  final String jobId;

  /// How many files are on this Quark once the copy is done.
  final int filesRestored;

  /// The drives whose files stayed on the backup drive.
  final List<String> leftOut;

  /// Wire IDs of the post-restore checklist steps already ticked off (#6086).
  final List<String> checklistDone;

  /// Whether a finished restore was dismissed with checklist steps still left,
  /// so Settings → Storage can offer to reopen it (#6086).
  final bool checklistDismissed;
}

DateTime? _time(Object? value) {
  if (value is! String) return null;
  final parsed = DateTime.tryParse(value);
  // Go's zero time means the backup did not say.
  return parsed == null || parsed.year <= 1 ? null : parsed.toLocal();
}
