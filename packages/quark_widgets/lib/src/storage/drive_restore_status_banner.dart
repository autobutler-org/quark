import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Where the copy of a restored Quark's files is.
enum DriveRestoreBannerPhase {
  /// Files are being copied from the backup drive.
  copying,

  /// The copy stopped before it finished.
  interrupted,

  /// Every file is back.
  done,
}

/// Tells someone signed in to a restored Quark how the copy of its files is
/// going, and what happened once it is done.
///
/// While [phase] is copying it draws [progress], 0 to 1. Interrupted offers
/// [onRetry]. Done says how many files came back ([filesRestored]), names
/// the drives whose files stayed on the backup drive ([leftOut]), says that
/// backups are paused, and offers [onDismiss]. [error] is why the last retry
/// or dismiss failed, in the caller's sentence.
///
/// Key prefixes: `drive_restore_status_banner` on the card,
/// `drive_restore_status_progress`, `drive_restore_status_retry`,
/// `drive_restore_status_dismiss`, and `drive_restore_status_error`.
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
    this.error,
    this.onRetry,
    this.onDismiss,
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

  /// Why the last retry or dismiss failed.
  final String? error;

  /// Called to carry on an interrupted copy. Null hides the button.
  final VoidCallback? onRetry;

  /// Called to put a finished restore away. Null hides the button.
  final VoidCallback? onDismiss;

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
                'Backups are paused so nothing is written over the backup '
                'you restored from. Choose a backup schedule below to '
                'start them again.',
                style: muted,
              ),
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
                  child: const Text('Got it'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
