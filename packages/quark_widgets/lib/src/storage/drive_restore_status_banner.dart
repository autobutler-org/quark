import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'drive_restore_status_banner/drive_restore_checklist_row.dart';

/// Where the copy of a restored Quark's files is.
enum DriveRestoreBannerPhase {
  /// Files are being copied from the backup drive.
  copying,

  /// The copy stopped before it finished.
  interrupted,

  /// Every file is back.
  done,
}

/// One step on the post-restore checklist shown to admins after a replacement
/// restore finishes (#6086).
enum DriveRestoreChecklistStep {
  /// Turn backup schedules back on (and suggest a second drive before reusing
  /// the restored drive).
  backups('backups', 'backups'),

  /// Everyone signs in again on each phone and computer.
  signIn('sign-in', 'sign_in'),

  /// Turn remote access back on.
  remoteAccess('remote-access', 'remote_access'),

  /// Confirm the 16-word Backup Key is still in the sealed envelope.
  backupKey('backup-key', 'backup_key');

  const DriveRestoreChecklistStep(this.wire, this.keySuffix);

  /// The wire ID accepted by `PUT /api/v1/storage/drive-restore/checklist`.
  final String wire;

  /// Suffix used in widget keys (`drive_restore_checklist_<keySuffix>`).
  final String keySuffix;

  /// Parses a wire ID from the Quark, or null for an unknown one.
  static DriveRestoreChecklistStep? tryParse(Object? wire) {
    for (final step in values) {
      if (step.wire == wire) return step;
    }
    return null;
  }
}

/// Tells someone signed in to a restored Quark how the copy of its files is
/// going, and what is left to do once it is done (#5393, #6086).
///
/// While [phase] is copying it draws [progress], 0 to 1. Interrupted offers
/// [onRetry]. Done says how many files came back ([filesRestored]), names
/// the drives whose files stayed on the backup drive ([leftOut]), states in
/// one line what did not come back, and—when [onToggleStep] or [onOpenStep]
/// is supplied for an admin—renders the four-item post-restore checklist with
/// [completedSteps] and [onDismiss]. [error] is why the last retry, checklist
/// update, or dismiss failed, in the caller's sentence.
///
/// Key prefixes: `drive_restore_status_banner` on the card,
/// `drive_restore_status_progress`, `drive_restore_status_retry`,
/// `drive_restore_status_dismiss`, `drive_restore_status_error`,
/// `drive_restore_what_did_not_return`, `drive_restore_checklist_<step>`,
/// `drive_restore_checklist_check_<step>`, and
/// `drive_restore_checklist_open_<step>`.
///
/// ```dart
/// DriveRestoreStatusBanner(
///   phase: DriveRestoreBannerPhase.copying,
///   driveName: 'Backup A',
///   progress: 0.4,
/// )
/// ```
class DriveRestoreStatusBanner extends StatelessWidget {
  /// Creates the banner for a restore from [driveName].
  const DriveRestoreStatusBanner({
    required this.phase,
    required this.driveName,
    this.progress = 0,
    this.filesRestored = 0,
    this.leftOut = const [],
    this.completedSteps = const {},
    this.error,
    this.onRetry,
    this.onDismiss,
    this.onToggleStep,
    this.onOpenStep,
    super.key,
  });

  /// Where the copy is.
  final DriveRestoreBannerPhase phase;

  /// The backup drive's name.
  final String driveName;

  /// How much is copied, 0 to 1.
  final double progress;

  /// How many files are on this Quark once the copy is done.
  final int filesRestored;

  /// The drives whose files stayed on the backup drive.
  final List<String> leftOut;

  /// Which post-restore checklist steps have been ticked off.
  final Set<DriveRestoreChecklistStep> completedSteps;

  /// Why the last retry, checklist update, or dismiss failed.
  final String? error;

  /// Called to carry on an interrupted copy. Null hides the button.
  final VoidCallback? onRetry;

  /// Called to put a finished restore away. Null hides the button.
  final VoidCallback? onDismiss;

  /// Called when an admin checks or unchecks a post-restore checklist step.
  final ValueChanged<DriveRestoreChecklistStep>? onToggleStep;

  /// Called when an admin taps a post-restore checklist step's screen link.
  final ValueChanged<DriveRestoreChecklistStep>? onOpenStep;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    final error = this.error?.trim();
    final percent = (progress.clamp(0, 1) * 100).round();
    final files = filesRestored == 1 ? '1 file' : '$filesRestored files';
    final showChecklist = onToggleStep != null || onOpenStep != null;
    final allDone =
        completedSteps.length >= DriveRestoreChecklistStep.values.length;

    final (
      IconData icon,
      Color color,
      String title,
      String body,
    ) = switch (phase) {
      DriveRestoreBannerPhase.copying => (
        QuarkIcons.restore,
        tokens.primary,
        'Copying your files back',
        'Your files are coming back from $driveName: $percent% so far. '
            'Keep the drive plugged in. You can use your Quark while '
            'this runs.',
      ),
      DriveRestoreBannerPhase.interrupted => (
        QuarkIcons.usb_outlined,
        tokens.warning,
        'Copying your files stopped',
        'Plug $driveName back in, then carry on. Files already copied '
            'are kept and are not copied twice.',
      ),
      DriveRestoreBannerPhase.done => (
        QuarkIcons.restore,
        tokens.success,
        'Your files are back',
        '$files came back from $driveName.',
      ),
    };

    return Card(
      key: const ValueKey('drive_restore_status_banner'),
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
                Icon(icon, color: color),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
              ],
            ),
            SizedBox(height: tokens.spacingSm),
            Text(body),
            if (phase == DriveRestoreBannerPhase.copying) ...[
              SizedBox(height: tokens.spacingSm),
              LinearProgressIndicator(
                key: const ValueKey('drive_restore_status_progress'),
                value: progress.clamp(0, 1).toDouble(),
                semanticsLabel: 'Files copied',
                semanticsValue: '$percent%',
              ),
            ],
            if (phase == DriveRestoreBannerPhase.done) ...[
              if (leftOut.isNotEmpty) ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  'The files from ${leftOut.join(', ')} were not copied. '
                  'They are still safe on $driveName.',
                ),
              ],
              SizedBox(height: tokens.spacingXs),
              Text(
                "What didn't come back: trash, version history, and anything "
                'newer than the backup.',
                key: const ValueKey('drive_restore_what_did_not_return'),
                style: muted,
              ),
              if (showChecklist) ...[
                SizedBox(height: tokens.spacingSm),
                const Divider(height: 1),
                SizedBox(height: tokens.spacingXs),
                DriveRestoreChecklistRow(
                  stepKey: DriveRestoreChecklistStep.backups.keySuffix,
                  title: 'Turn backups back on',
                  description:
                      'Backups are paused on the old drives so the restored '
                      "backup isn't written over. $driveName is now your only "
                      'copy — back up onto a second drive before reusing it.',
                  actionLabel: 'Backup schedules',
                  checked: completedSteps.contains(
                    DriveRestoreChecklistStep.backups,
                  ),
                  onToggle: onToggleStep == null
                      ? null
                      : () => onToggleStep!(DriveRestoreChecklistStep.backups),
                  onOpen: onOpenStep == null
                      ? null
                      : () => onOpenStep!(DriveRestoreChecklistStep.backups),
                ),
                DriveRestoreChecklistRow(
                  stepKey: DriveRestoreChecklistStep.signIn.keySuffix,
                  title: 'Everyone signs in again',
                  description:
                      'Sign in again on each phone and computer. Old sign-ins '
                      "don't come back, and phone auto-backup stops until "
                      'each phone signs in.',
                  actionLabel: 'Open People',
                  checked: completedSteps.contains(
                    DriveRestoreChecklistStep.signIn,
                  ),
                  onToggle: onToggleStep == null
                      ? null
                      : () => onToggleStep!(DriveRestoreChecklistStep.signIn),
                  onOpen: onOpenStep == null
                      ? null
                      : () => onOpenStep!(DriveRestoreChecklistStep.signIn),
                ),
                DriveRestoreChecklistRow(
                  stepKey: DriveRestoreChecklistStep.remoteAccess.keySuffix,
                  title: 'Turn remote access back on',
                  description:
                      "Pairing doesn't come back after a restore. Set up "
                      'remote access again so devices can reach this Quark '
                      'away from home.',
                  actionLabel: 'Open Network',
                  checked: completedSteps.contains(
                    DriveRestoreChecklistStep.remoteAccess,
                  ),
                  onToggle: onToggleStep == null
                      ? null
                      : () => onToggleStep!(
                          DriveRestoreChecklistStep.remoteAccess,
                        ),
                  onOpen: onOpenStep == null
                      ? null
                      : () =>
                            onOpenStep!(DriveRestoreChecklistStep.remoteAccess),
                ),
                DriveRestoreChecklistRow(
                  stepKey: DriveRestoreChecklistStep.backupKey.keySuffix,
                  title: 'Check the Backup Key',
                  description:
                      'This Quark keeps the same 16 words. Confirm they are '
                      'still in the sealed envelope.',
                  actionLabel: 'Check Backup Key',
                  checked: completedSteps.contains(
                    DriveRestoreChecklistStep.backupKey,
                  ),
                  onToggle: onToggleStep == null
                      ? null
                      : () =>
                            onToggleStep!(DriveRestoreChecklistStep.backupKey),
                  onOpen: onOpenStep == null
                      ? null
                      : () => onOpenStep!(DriveRestoreChecklistStep.backupKey),
                ),
              ] else ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  'Backups are paused so nothing is written over the backup '
                  'you restored from. Choose a backup schedule below to '
                  'start them again.',
                  style: muted,
                ),
              ],
            ],
            if (error != null && error.isNotEmpty) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                error,
                key: const ValueKey('drive_restore_status_error'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.error,
                ),
              ),
            ],
            if (phase == DriveRestoreBannerPhase.interrupted &&
                onRetry != null) ...[
              SizedBox(height: tokens.spacingSm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton(
                  key: const ValueKey('drive_restore_status_retry'),
                  onPressed: onRetry,
                  child: const Text('Carry on copying'),
                ),
              ),
            ],
            if (phase == DriveRestoreBannerPhase.done && onDismiss != null) ...[
              SizedBox(height: tokens.spacingSm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('drive_restore_status_dismiss'),
                  onPressed: onDismiss,
                  child: Text(
                    showChecklist
                        ? (allDone ? 'Done' : 'Dismiss for now')
                        : 'Got it',
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
