import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/quark_update_status.dart';
import '../theme/quark_tokens.dart';
import 'quark_updates_status_card/quark_update_status_badge.dart';
import 'quark_updates_status_card/quark_update_version_row.dart';

/// Displays the current Quark version, any available update version, plain-
/// language status (up to date, update ready, installing, waiting, returned
/// to previous version, or paused), and buttons to check now, postpone an
/// in-flight update, or restart the device to finish a downloaded one.
///
/// Data in, callbacks out: the caller supplies all plain-language copy, version
/// labels, and error sentences, and decides what happens when the user taps
/// Check for updates, Postpone for now, Restart device, or a release-notes
/// link. Restarting interrupts everyone, so the caller asks first.
///
/// Honors reduced motion through `QuarkUpdateStatusBadge` and `QuarkLoader`.
///
/// Key prefixes: `updates_status_card`, `updates_status_badge`,
/// `updates_status_message`, `updates_rollback_note`,
/// `updates_installed_version`, `updates_available_version`,
/// `updates_release_notes_button`, `updates_available_notes_button`,
/// `updates_last_checked`, `updates_next_retry`, `updates_check_now_button`,
/// `updates_defer_button`, `updates_restart_device_button`, and
/// `updates_status_error`.
///
/// ```dart
/// QuarkUpdatesStatusCard(
///   state: QuarkUpdateState.updateReady,
///   headline: 'Update ready',
///   message: 'Version v0.43.0 is ready and will finish installing when the device restarts.',
///   installedVersion: 'v0.42.0',
///   availableVersion: 'v0.43.0',
///   onCheckNow: controller.checkNow,
///   canRestartDevice: true,
///   onRestartDevice: confirmRestart,
/// );
/// ```
class QuarkUpdatesStatusCard extends StatelessWidget {
  /// Creates an updates status card.
  const QuarkUpdatesStatusCard({
    required this.state,
    required this.headline,
    required this.message,
    required this.installedVersion,
    this.availableVersion,
    this.rollbackNote,
    this.lastCheckedLabel,
    this.nextRetryLabel,
    this.isLoading = false,
    this.isCheckingNow = false,
    this.canCheckNow = false,
    this.canDefer = false,
    this.isDeferring = false,
    this.canRestartDevice = false,
    this.error,
    this.onCheckNow,
    this.onDefer,
    this.onRestartDevice,
    this.onOpenInstalledReleaseNotes,
    this.onOpenAvailableReleaseNotes,
    super.key,
  });

  /// Visual state controlling the badge icon, loader, and accent token.
  final QuarkUpdateState state;

  /// Plain-language status headline such as `"Up to date"` or `"Update ready"`.
  final String headline;

  /// Plain-language status explanation written for non-technical users.
  final String message;

  /// Formatted version label currently running on the Quark.
  final String installedVersion;

  /// Formatted version label ready to install when the device restarts, or
  /// null.
  final String? availableVersion;

  /// Optional plain-language explanation when an earlier update rolled back.
  final String? rollbackNote;

  /// Optional readable timestamp of the last check, such as `"Last checked: ..."`.
  final String? lastCheckedLabel;

  /// Optional readable timestamp of the next automatic retry after a failure.
  final String? nextRetryLabel;

  /// True on the very first load when no status has arrived yet.
  final bool isLoading;

  /// True while a manual Check for updates request is being queued.
  final bool isCheckingNow;

  /// Whether the Check for updates button should be interactive.
  final bool canCheckNow;

  /// Whether an active update check can be postponed right now.
  final bool canDefer;

  /// True while a postpone request is in flight.
  final bool isDeferring;

  /// Whether a downloaded update is waiting and the device can restart to
  /// finish it. Shows the Restart device button.
  final bool canRestartDevice;

  /// Caller-composed error sentence to display below the actions, or null.
  final String? error;

  /// Called when the admin taps Check for updates. Null disables the button.
  final VoidCallback? onCheckNow;

  /// Called when the admin taps Postpone for now. Null disables the button.
  final VoidCallback? onDefer;

  /// Called when the admin taps Restart device. Null disables the button.
  final VoidCallback? onRestartDevice;

  /// Called when the admin taps "What's in this release" for the installed
  /// version. Null hides the link.
  final VoidCallback? onOpenInstalledReleaseNotes;

  /// Called when the admin taps "What's in this update" for [availableVersion].
  /// Null hides the link.
  final VoidCallback? onOpenAvailableReleaseNotes;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    if (isLoading) {
      return Card(
        key: const ValueKey('updates_status_card'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingLg),
          child: const Center(child: QuarkLoader()),
        ),
      );
    }

    return Card(
      key: const ValueKey('updates_status_card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            QuarkUpdateStatusBadge(state: state, headline: headline),
            if (message.isNotEmpty) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                message,
                key: const ValueKey('updates_status_message'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.cardForeground,
                ),
              ),
            ],
            if (rollbackNote != null) ...[
              SizedBox(height: tokens.spacingSm),
              DecoratedBox(
                key: const ValueKey('updates_rollback_note'),
                decoration: BoxDecoration(
                  color: tokens.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  border: Border.all(
                    color: tokens.warning.withValues(alpha: 0.35),
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.all(tokens.spacingSm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(QuarkIcons.restore, size: 18, color: tokens.warning),
                      SizedBox(width: tokens.spacingSm),
                      Expanded(
                        child: Text(
                          rollbackNote!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tokens.cardForeground,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            SizedBox(height: tokens.spacingMd),
            Divider(height: 1, color: tokens.border),
            SizedBox(height: tokens.spacingMd),
            Wrap(
              spacing: tokens.spacingXl,
              runSpacing: tokens.spacingMd,
              children: [
                QuarkUpdateVersionRow(
                  label: 'Current version',
                  version: installedVersion,
                  versionKey: const ValueKey('updates_installed_version'),
                  releaseNotesLabel: "What's in this release",
                  releaseNotesKey: const ValueKey(
                    'updates_release_notes_button',
                  ),
                  onOpenReleaseNotes: onOpenInstalledReleaseNotes,
                ),
                if (availableVersion != null)
                  QuarkUpdateVersionRow(
                    label: 'Available update',
                    version: availableVersion!,
                    versionKey: const ValueKey('updates_available_version'),
                    caption: 'Installs when the device restarts',
                    releaseNotesLabel: "What's in this update",
                    releaseNotesKey: const ValueKey(
                      'updates_available_notes_button',
                    ),
                    onOpenReleaseNotes: onOpenAvailableReleaseNotes,
                  ),
              ],
            ),
            if (lastCheckedLabel != null || nextRetryLabel != null) ...[
              SizedBox(height: tokens.spacingSm),
              if (lastCheckedLabel != null)
                Text(
                  lastCheckedLabel!,
                  key: const ValueKey('updates_last_checked'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
              if (nextRetryLabel != null) ...[
                SizedBox(height: tokens.spacingXs),
                Text(
                  nextRetryLabel!,
                  key: const ValueKey('updates_next_retry'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.secondaryForeground,
                  ),
                ),
              ],
            ],
            if (state != QuarkUpdateState.unavailable) ...[
              SizedBox(height: tokens.spacingMd),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  if (canRestartDevice)
                    FilledButton.icon(
                      key: const ValueKey('updates_restart_device_button'),
                      onPressed: onRestartDevice,
                      icon: const Icon(QuarkIcons.restart, size: 18),
                      label: const Text('Restart device'),
                    ),
                  FilledButton.icon(
                    key: const ValueKey('updates_check_now_button'),
                    onPressed: canCheckNow ? onCheckNow : null,
                    icon: isCheckingNow
                        ? const QuarkLoader(size: 16)
                        : const Icon(QuarkIcons.update, size: 18),
                    label: Text(
                      isCheckingNow ? 'Starting check…' : 'Check for updates',
                    ),
                  ),
                  if (canDefer)
                    OutlinedButton.icon(
                      key: const ValueKey('updates_defer_button'),
                      onPressed: isDeferring ? null : onDefer,
                      icon: isDeferring
                          ? const QuarkLoader(size: 16)
                          : const Icon(QuarkIcons.schedule_rounded, size: 18),
                      label: Text(
                        isDeferring ? 'Postponing…' : 'Postpone for now',
                      ),
                    ),
                ],
              ),
            ],
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                error!,
                key: const ValueKey('updates_status_error'),
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
