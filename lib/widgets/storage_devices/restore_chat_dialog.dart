import 'package:flutter/widgets.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/storage_devices/restore_backup_dialog.dart';

/// Asks an admin to restore the chat from this snapshot-backup drive, and to
/// enter their own login password again (#2428): a [RestoreBackupDialog] that
/// says the restore replaces an empty chat only, and goes back only onto the
/// accounts the backup was taken from (#5150).
///
/// Pops as [RestoreBackupDialog] does. Keys: `restore_chat_password`,
/// `restore_chat_cancel` and `restore_chat_confirm`.
class RestoreChatDialog extends StatelessWidget {
  /// Creates the dialog. [runs] are the drive's backups, newest first.
  const RestoreChatDialog({this.runs = const [], super.key});

  /// The backups the restore can read, newest first.
  final List<BackupRun> runs;

  @override
  Widget build(BuildContext context) {
    return RestoreBackupDialog(
      title: 'Restore chat from this drive',
      keyPrefix: 'restore_chat',
      runs: runs,
      paragraphs: const [
        'The restore replaces an empty chat. If chat already has messages or '
            'channels, it is refused and nothing changes.',
        'It only goes back onto the accounts the backup was taken from. If an '
            'account was renamed or made again in a different order since, or is '
            'still waiting for approval, it is refused and nothing changes. '
            'The same goes for a group a channel is shared with. '
            'An account made again in the same order, with the same username, is '
            'taken as the same account.',
        'Anyone whose account was deleted since the backup is named, and '
            'their messages show no author.',
        'Each person unlocks chat with the password they had when the '
            'backup was taken.',
      ],
    );
  }
}
