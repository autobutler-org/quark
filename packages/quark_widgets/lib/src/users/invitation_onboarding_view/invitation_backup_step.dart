import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// The offer to turn on phone photo backup with one tap: step 3 of
/// family-member onboarding on phones (#4450), and the page after any other
/// first sign-in on a phone (#5571). A plain sentence says photos stay on the
/// Quark at home; once backup is on, it shows a plain progress message and a
/// button to open Photos.
///
/// Keys: `invite_backup_enable`, `invite_backup_skip`,
/// `invite_backup_progress`, and `invite_open_photos`.
///
/// ```dart
/// InvitationBackupStep(
///   onEnableBackup: turnOnBackup,
///   onSkip: () => context.go('/files'),
///   onOpenPhotos: () => context.go('/photos'),
/// );
/// ```
class InvitationBackupStep extends StatelessWidget {
  /// Creates the photo-backup onboarding step.
  const InvitationBackupStep({
    required this.onEnableBackup,
    required this.onSkip,
    required this.onOpenPhotos,
    this.isEnabling = false,
    this.backupEnabled = false,
    this.isBackupRunning = false,
    this.backupStatusText,
    this.backupError,
    this.remoteAccessReady = false,
    super.key,
  });

  /// Turns on phone photo backup in one tap.
  final VoidCallback onEnableBackup;

  /// Skips photo backup for now and lands in Photos.
  final VoidCallback onSkip;

  /// Moves on to Photos once photo backup has been turned on.
  final VoidCallback onOpenPhotos;

  /// Whether turning on photo backup is in progress.
  final bool isEnabling;

  /// Whether phone photo backup is now turned on.
  final bool backupEnabled;

  /// Whether a backup run is currently copying photos.
  final bool isBackupRunning;

  /// Plain-language backup progress text, such as "Backing up 12 of 480".
  final String? backupStatusText;

  /// Plain-language error if photo backup could not start, or null.
  final String? backupError;

  /// Whether automatic per-device remote access setup finished for this phone.
  final bool remoteAccessReady;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          backupEnabled
              ? QuarkIcons.check_circle_outline
              : QuarkIcons.photo_library,
          size: 56,
          color: theme.colorScheme.primary,
          semanticLabel: backupEnabled ? 'Photo backup is on' : 'Photo backup',
        ),
        SizedBox(height: tokens.spacingMd),
        Text(
          backupEnabled ? 'Photo backup is on' : "Back up your phone's photos?",
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          backupEnabled
              ? 'Your photos and videos are being copied to your Quark at '
                    'home. You can start browsing Photos while this runs.'
              : 'Your photos and videos stay on your Quark at home — never in '
                    "someone else's cloud. Nothing is deleted from your phone.",
          style: theme.textTheme.bodyMedium?.copyWith(
            color: tokens.mutedForeground,
          ),
          textAlign: TextAlign.center,
        ),
        if (remoteAccessReady) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            'Your phone is also set up to reach your Quark away from home.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.mutedForeground,
            ),
            textAlign: TextAlign.center,
          ),
        ],
        if (backupError != null) ...[
          SizedBox(height: tokens.spacingMd),
          Container(
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
            ),
            child: Text(
              backupError!,
              style: TextStyle(color: theme.colorScheme.onErrorContainer),
            ),
          ),
        ],
        if (backupEnabled && backupStatusText != null) ...[
          SizedBox(height: tokens.spacingLg),
          Container(
            key: const ValueKey('invite_backup_progress'),
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (isBackupRunning) ...[
                  const QuarkLoader(size: 16),
                  SizedBox(width: tokens.spacingSm),
                ],
                Flexible(
                  child: Text(
                    backupStatusText!,
                    style: theme.textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
        ],
        SizedBox(height: tokens.spacingLg),
        if (backupEnabled)
          FilledButton(
            key: const ValueKey('invite_open_photos'),
            onPressed: onOpenPhotos,
            child: const Text('Go to Photos'),
          )
        else ...[
          FilledButton(
            key: const ValueKey('invite_backup_enable'),
            onPressed: isEnabling ? null : onEnableBackup,
            child: isEnabling
                ? const QuarkLoader(size: 20)
                : const Text('Turn on photo backup'),
          ),
          SizedBox(height: tokens.spacingSm),
          TextButton(
            key: const ValueKey('invite_backup_skip'),
            onPressed: isEnabling ? null : onSkip,
            child: const Text('Not now'),
          ),
        ],
      ],
    );
  }
}
