import 'package:quark/models/drive_restore.dart';

const _months = [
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

/// [time] as the restore screens say a day: "Nov 2, 2026". Null is empty.
String driveRestoreDate(DateTime? time) =>
    time == null ? '' : '${_months[time.month - 1]} ${time.day}, ${time.year}';

/// Why [drive] cannot bring a Quark back, or null when it can.
String? driveRestoreUnavailable(DriveRestoreDrive drive) =>
    switch (drive.kind) {
      DriveRestoreDriveKind.restorable => null,
      DriveRestoreDriveKind.noBackupKey =>
        'This drive was made before Backup Keys, so only the Quark that '
            'wrote it can open it. You can still set up a new Quark below.',
      DriveRestoreDriveKind.legacy =>
        'This drive holds an older kind of backup that cannot bring a whole '
            'Quark back. Set up a new Quark below; the files on the drive '
            'are not changed.',
    };
