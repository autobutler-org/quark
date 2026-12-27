/// The one thing most worth saying about a computer's folder backup (#5579),
/// as the Quark works it out from the last report and its own clock.
enum ComputerBackupState {
  /// Turned off, or no folder added.
  off('off'),

  /// The storage device it backs up to is not attached.
  driveOffline('driveOffline'),

  /// A folder was missing or unreadable, so what is in it was not checked.
  folderMissing('folderMissing'),

  /// Some files could not be backed up.
  failed('failed'),

  /// No run has finished for 7 days.
  stalled('stalled'),

  /// The computer has not reported for 24 hours.
  offline('offline'),

  /// Files are still to be sent, or the first run has not finished.
  filesLeft('filesLeft'),

  /// None of the others. Skipped files and files deleted on the Quark are
  /// counted beside it, and are to be shown beside it.
  upToDate('upToDate'),

  /// A state a newer Quark sent that this app does not know. Never read it as
  /// up to date.
  unknown('');

  const ComputerBackupState(this.wireValue);

  /// The value in the response's `state`.
  final String wireValue;

  /// Parses [raw] from JSON, giving [unknown] for anything unrecognized.
  static ComputerBackupState parse(Object? raw) =>
      values.firstWhere((s) => s.wireValue == raw, orElse: () => unknown);
}

/// Why folder backup left a file or folder out, as a key of
/// [ComputerBackupReport.skipped]. The Quark keeps any word, so a newer app may
/// send others.
abstract final class ComputerBackupSkipReason {
  /// Folders tools make again when needed, such as `node_modules`.
  static const toolFolders = 'toolFolders';

  /// Links, which are never followed.
  static const links = 'links';

  /// Network drives inside an added folder.
  static const networkDrives = 'networkDrives';

  /// Files with nothing in them.
  static const emptyFiles = 'emptyFiles';

  /// Files over the size limit.
  static const tooLarge = 'tooLarge';

  /// Files that could not be read.
  static const unreadable = 'unreadable';

  /// Files that are only in iCloud or OneDrive.
  static const cloudOnly = 'cloudOnly';

  /// Large files that change too often to keep sending.
  static const changesTooOften = 'changesTooOften';

  /// Files past the limit on how many one computer backs up.
  static const overLimit = 'overLimit';
}

/// What a computer says about its folder backup (#5579): counts only, never
/// the name of a file or folder.
class ComputerBackupReport {
  /// Creates a report.
  const ComputerBackupReport({
    required this.name,
    required this.backupEnabled,
    required this.filesBackedUp,
    required this.filesLeft,
    required this.filesFailed,
    required this.filesDeletedOnQuark,
    required this.folders,
    required this.foldersMissing,
    required this.foldersUnreadable,
    this.targetSerial = '',
    this.skipped = const {},
    this.lastFinishedAt,
  });

  /// What the person calls the computer, at most 120 characters.
  final String name;

  /// Whether folder backup is turned on.
  final bool backupEnabled;

  /// The storage device it backs up to, empty for built-in storage.
  final String targetSerial;

  /// How many files are on the Quark as they are now. The four file counts do
  /// not overlap, and none of them counts a skipped file.
  final int filesBackedUp;

  /// How many files are still to be sent.
  final int filesLeft;

  /// How many files could not be sent.
  final int filesFailed;

  /// How many files were backed up and then deleted on the Quark.
  final int filesDeletedOnQuark;

  /// How many files or folders were left out, by [ComputerBackupSkipReason].
  final Map<String, int> skipped;

  /// How many folders the person added.
  final int folders;

  /// How many of [folders] were not there.
  final int foldersMissing;

  /// How many of [folders] could not be read.
  final int foldersUnreadable;

  /// When a whole run last finished, or null if none has.
  final DateTime? lastFinishedAt;

  /// The request body.
  Map<String, dynamic> toJson() => {
    'name': name,
    'backupEnabled': backupEnabled,
    'targetSerial': targetSerial,
    'filesBackedUp': filesBackedUp,
    'filesLeft': filesLeft,
    'filesFailed': filesFailed,
    'filesDeletedOnQuark': filesDeletedOnQuark,
    'skipped': skipped,
    'folders': folders,
    'foldersMissing': foldersMissing,
    'foldersUnreadable': foldersUnreadable,
    'lastFinishedAt': ?lastFinishedAt?.toUtc().toIso8601String(),
  };
}

/// One of the account's computers, as `GET /api/v1/computer-backups` lists it
/// (#5579): its last [report], and what the Quark makes of it now.
class ComputerBackup {
  /// Creates a computer.
  const ComputerBackup({
    required this.id,
    required this.state,
    required this.report,
    required this.filesTotal,
    required this.targetDriveOnline,
    required this.reportedAt,
  });

  /// Parses one entry of the response's `computers`. A missing count throws a
  /// [FormatException] rather than reading as zero.
  factory ComputerBackup.fromJson(Map<String, dynamic> json) {
    if (json case {
      'id': final String id,
      'name': final String name,
      'state': final String state,
      'backupEnabled': final bool backupEnabled,
      'targetSerial': final String targetSerial,
      'targetDriveOnline': final bool targetDriveOnline,
      'filesTotal': final int filesTotal,
      'filesBackedUp': final int filesBackedUp,
      'filesLeft': final int filesLeft,
      'filesFailed': final int filesFailed,
      'filesDeletedOnQuark': final int filesDeletedOnQuark,
      'skipped': final Map<String, dynamic> skipped,
      'folders': final int folders,
      'foldersMissing': final int foldersMissing,
      'foldersUnreadable': final int foldersUnreadable,
      'reportedAt': final String reportedAt,
    }) {
      final finished = json['lastFinishedAt'];
      return ComputerBackup(
        id: id,
        state: ComputerBackupState.parse(state),
        filesTotal: filesTotal,
        targetDriveOnline: targetDriveOnline,
        reportedAt: DateTime.parse(reportedAt),
        report: ComputerBackupReport(
          name: name,
          backupEnabled: backupEnabled,
          targetSerial: targetSerial,
          filesBackedUp: filesBackedUp,
          filesLeft: filesLeft,
          filesFailed: filesFailed,
          filesDeletedOnQuark: filesDeletedOnQuark,
          skipped: {
            for (final MapEntry(:key, :value) in skipped.entries)
              if (value is int) key: value,
          },
          folders: folders,
          foldersMissing: foldersMissing,
          foldersUnreadable: foldersUnreadable,
          lastFinishedAt: finished is String ? DateTime.parse(finished) : null,
        ),
      );
    }
    throw const FormatException('Invalid computer backup');
  }

  /// The id the app made up and keeps on that computer.
  final String id;

  /// What most needs saying about the backup now.
  final ComputerBackupState state;

  /// What the computer last said.
  final ComputerBackupReport report;

  /// The sum of the report's four file counts.
  final int filesTotal;

  /// Whether the report's storage device is attached to the Quark now.
  final bool targetDriveOnline;

  /// When the computer reported, by the Quark's clock.
  final DateTime reportedAt;
}
