import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/drive_restore_folder_item.dart';
import '../theme/quark_tokens.dart';

/// Shows what a backup would bring back and asks before restoring.
///
/// Everything is in the caller's words: [backupTime] is when the backup was
/// made, [folders] the drives it holds, [totalSize] how much will be copied.
/// When a drive in the backup is not plugged in, a switch asks whether its
/// files are copied onto this Quark ([missingToBuiltIn]) or left on the
/// backup drive. While [isRestoring] the buttons give way to a loader and a
/// sentence that says to wait. [error] is why a restore was refused.
///
/// Key prefixes: `drive_restore_confirm_restore`,
/// `drive_restore_confirm_back`, `drive_restore_confirm_missing_switch`,
/// `drive_restore_confirm_working`, `drive_restore_confirm_error`, and
/// `drive_restore_confirm_folder_<name>` on each drive's row.
///
/// ```dart
/// DriveRestoreConfirmation(
///   driveName: 'Backup A',
///   backupTime: 'Nov 2, 2026',
///   accounts: 3,
///   admins: const ['ada'],
///   folders: const [
///     DriveRestoreFolderItem(name: 'Built-in storage', size: '1.2 GB'),
///   ],
///   totalSize: '1.2 GB',
///   missingToBuiltIn: true,
///   onMissingToBuiltInChanged: (value) {},
///   onRestore: () {},
///   onBack: () {},
/// )
/// ```
class DriveRestoreConfirmation extends StatelessWidget {
  /// Creates the confirmation for the backup on [driveName].
  const DriveRestoreConfirmation({
    required this.driveName,
    required this.backupTime,
    required this.accounts,
    required this.folders,
    required this.totalSize,
    required this.missingToBuiltIn,
    required this.onMissingToBuiltInChanged,
    required this.onRestore,
    required this.onBack,
    this.admins = const [],
    this.isRestoring = false,
    this.error,
    super.key,
  });

  /// The backup drive's name.
  final String driveName;

  /// When the backup was made, as "Nov 2, 2026". Blank leaves it out.
  final String backupTime;

  /// How many accounts come back.
  final int accounts;

  /// The usernames of the admins among them.
  final List<String> admins;

  /// The drives the backup holds.
  final List<DriveRestoreFolderItem> folders;

  /// How much will be copied onto this Quark, as "1.2 GB".
  final String totalSize;

  /// Whether the files of a drive that is not plugged in are copied onto
  /// this Quark's built-in storage.
  final bool missingToBuiltIn;

  /// Called when the switch for missing drives is flipped.
  final ValueChanged<bool> onMissingToBuiltInChanged;

  /// Whether the restore is running.
  final bool isRestoring;

  /// Why the restore was refused, in the caller's sentence.
  final String? error;

  /// Called when "Restore everything from this drive" is tapped.
  final VoidCallback onRestore;

  /// Called when Back is tapped.
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    final error = this.error?.trim();
    final missing = [
      for (final folder in folders)
        if (!folder.attached) folder.name,
    ];
    final people = accounts == 1 ? '1 account' : '$accounts accounts';
    final when = backupTime.trim().isEmpty ? '' : ' from $backupTime';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'This is what comes back',
          style: theme.textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          'The backup on $driveName$when holds $people and $totalSize of '
          'files.',
          textAlign: TextAlign.center,
        ),
        if (admins.isNotEmpty) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            'Afterward, sign in with the name and password you used on '
            'your old Quark. ${admins.join(', ')} can manage it.',
            style: muted,
            textAlign: TextAlign.center,
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        for (final folder in folders)
          Padding(
            key: ValueKey('drive_restore_confirm_folder_${folder.name}'),
            padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    folder.attached
                        ? folder.name
                        : '${folder.name} (not plugged in)',
                  ),
                ),
                SizedBox(width: tokens.spacingSm),
                Text(folder.size, style: muted),
              ],
            ),
          ),
        if (missing.isNotEmpty) ...[
          SizedBox(height: tokens.spacingSm),
          SwitchListTile(
            key: const ValueKey('drive_restore_confirm_missing_switch'),
            contentPadding: EdgeInsets.zero,
            value: missingToBuiltIn,
            onChanged: isRestoring ? null : onMissingToBuiltInChanged,
            title: Text(
              missing.length == 1
                  ? 'Copy the files from ${missing.first} onto this Quark'
                  : 'Copy the files from those drives onto this Quark',
            ),
            subtitle: Text(
              missingToBuiltIn
                  ? 'They go in a folder of their own on built-in storage.'
                  : 'They stay safe on the backup drive, and are not '
                        'copied.',
            ),
          ),
        ],
        if (error != null && error.isNotEmpty) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            error,
            key: const ValueKey('drive_restore_confirm_error'),
            style: theme.textTheme.bodyMedium?.copyWith(color: tokens.error),
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        if (isRestoring) ...[
          const Center(
            child: QuarkLoader(
              key: ValueKey('drive_restore_confirm_working'),
              size: 32,
            ),
          ),
          SizedBox(height: tokens.spacingSm),
          const Text(
            'Bringing your Quark back. This can take a few minutes. Keep '
            'the backup drive plugged in and this page open.',
            textAlign: TextAlign.center,
          ),
        ] else ...[
          FilledButton(
            key: const ValueKey('drive_restore_confirm_restore'),
            onPressed: onRestore,
            child: const Text(
              'Restore everything from this drive',
              textAlign: TextAlign.center,
            ),
          ),
          SizedBox(height: tokens.spacingSm),
          TextButton(
            key: const ValueKey('drive_restore_confirm_back'),
            onPressed: onBack,
            child: const Text('Back'),
          ),
          SizedBox(height: tokens.spacingXs),
          Text(
            'Nothing on the backup drive is changed or removed.',
            style: muted,
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}
