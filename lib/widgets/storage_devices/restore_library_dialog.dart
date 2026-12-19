import 'package:flutter/widgets.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/storage_devices/restore_backup_dialog.dart';

/// Asks an admin to restore everyone's albums, favorites and account settings
/// from this snapshot-backup drive, and to enter their own login password
/// again (#4214): a [RestoreBackupDialog] that says the restore is refused
/// once anyone has albums or favorites, and goes back only onto the accounts
/// the backup was taken from (#5150).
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
        'It only goes back onto the accounts the backup was taken from. If an '
            'account was renamed or made again in a different order since, or is '
            'still waiting for approval, it is refused and nothing changes. '
            'An account made again in the same order, with the same username, is '
            'taken as the same account.',
        'Anyone whose account was deleted since the backup is named, and '
            'their albums and favorites are left out.',
        'Restore the files as well, so the photos in the albums are there '
            'to show.',
      ],
    );
  }
}
