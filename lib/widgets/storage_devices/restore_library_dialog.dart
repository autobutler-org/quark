import 'package:flutter/widgets.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/storage_devices/restore_backup_dialog.dart';

/// Asks an admin to restore everyone's albums, favorites and account settings
/// from this snapshot-backup drive, and to enter their own login password
/// again (#4214): a [RestoreBackupDialog] that says the restore is refused
/// once anyone has albums or favorites, and that accounts are matched by
/// username and must be created first.
///
/// Pops as [RestoreBackupDialog] does. Keys: `restore_library_password`,
/// `restore_library_cancel` and `restore_library_confirm`.
class RestoreLibraryDialog extends StatelessWidget {
  /// Creates the dialog. [runs] are the drive's backups, newest first.
  const RestoreLibraryDialog({this.runs = const [], super.key});

  /// The backups the restore can read, newest first.
  final List<BackupRun> runs;

  @override
  Widget build(BuildContext context) {
    return RestoreBackupDialog(
      title: 'Restore albums and favorites from this drive',
      keyPrefix: 'restore_library',
      runs: runs,
      paragraphs: const [
        'This brings back everyone\'s albums, favorites and personal '
            'settings. If anyone already has albums or favorites, it is '
            'refused and nothing changes.',
        'The backup does not carry accounts. Each person is matched by '
            'username, so create their accounts first.',
        'Restore the files as well, so the photos in the albums are there '
            'to show.',
      ],
    );
  }
}
