import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Tells someone setting up a Quark that a backup drive from another Quark
/// is plugged in, and offers to restore from it.
///
/// [driveName] names the drive and [lastBackup] says when it was last backed
/// up onto, in the caller's words ("Nov 2, 2026"). A drive that cannot
/// restore passes [unavailableReason] instead of [onRestore]: the sentence is
/// shown and the button is not. Setting up a new Quark stays where the
/// caller put it, below this card.
///
/// Key prefixes: `drive_restore_found_card` on the card,
/// `drive_restore_found_restore` on the button, and
/// `drive_restore_found_reason` on [unavailableReason]. When [id] is set
/// they become `drive_restore_found_<id>_card`, `_restore` and `_reason`.
///
/// ```dart
/// DriveRestoreFoundCard(
///   driveName: 'Backup A',
///   lastBackup: 'Nov 2, 2026',
///   onRestore: () {},
/// )
/// ```
class DriveRestoreFoundCard extends StatelessWidget {
  /// Creates the card for the drive [driveName].
  const DriveRestoreFoundCard({
    required this.driveName,
    this.lastBackup,
    this.unavailableReason,
    this.onRestore,
    this.id,
    super.key,
  });

  /// The backup drive's name.
  final String driveName;

  /// When the drive was last backed up onto. Null or blank leaves it out.
  final String? lastBackup;

  /// Why this drive cannot restore a Quark. Null when it can.
  final String? unavailableReason;

  /// Called when "Restore everything from this drive" is tapped. Null hides
  /// the button.
  final VoidCallback? onRestore;

  /// Distinguishes keys when several drives are listed.
  final String? id;

  String _key(String suffix) => id?.isNotEmpty == true
      ? 'drive_restore_found_${id}_$suffix'
      : 'drive_restore_found_$suffix';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final lastBackup = this.lastBackup?.trim();
    final reason = unavailableReason?.trim();
    final canRestore = onRestore != null && (reason == null || reason.isEmpty);

    return Card(
      key: ValueKey(_key('card')),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(QuarkIcons.usb_outlined, color: tokens.primary),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Text(
                    'We found a backup drive',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.spacingSm),
            Text(
              lastBackup == null || lastBackup.isEmpty
                  ? '$driveName holds a backup of another Quark.'
                  : '$driveName holds a backup of another Quark, last '
                        'backed up $lastBackup.',
            ),
            SizedBox(height: tokens.spacingSm),
            if (canRestore) ...[
              Text(
                'You can bring back its accounts, files, photos and '
                'settings. The backup drive is not changed.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
              FilledButton(
                key: ValueKey(_key('restore')),
                onPressed: onRestore,
                child: const Text(
                  'Restore everything from this drive',
                  textAlign: TextAlign.center,
                ),
              ),
            ] else if (reason != null && reason.isNotEmpty)
              Text(
                reason,
                key: ValueKey(_key('reason')),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
