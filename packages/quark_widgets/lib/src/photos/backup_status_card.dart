import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/backup_status_device_item.dart';
import '../theme/quark_tokens.dart';

/// Displays one phone or computer's backup status in plain words (#3701):
/// a calm, tone-coded headline such as `"All 4,212 photos on this phone are
/// safe"` or `"38 not yet on your Quark"`, an optional tappable compact chip
/// (`"38 not yet"`), supporting facts, and caller-provided action callbacks.
///
/// Key prefixes: `backup_status_card_<id>` on the card,
/// `backup_status_headline_<id>` on the headline text,
/// `backup_status_pending_<id>` on the pending chip,
/// `backup_status_back_up_<id>` on Back up now,
/// `backup_status_retry_<id>` on Retry all,
/// `backup_status_access_<id>` on Change which photos, and
/// `backup_status_forget_<id>` on Remove from this list.
///
/// ```dart
/// BackupStatusCard(
///   device: BackupStatusDeviceItem(
///     id: 'phone-1',
///     name: "Mom's iPhone",
///     headline: 'All 4,212 photos on this phone are safe',
///     tone: BackupStatusTone.safe,
///     isThisDevice: true,
///   ),
/// );
/// ```
class BackupStatusCard extends StatelessWidget {
  /// Creates a backup status card for [device].
  const BackupStatusCard({
    required this.device,
    this.onTapPending,
    this.onBackUpNow,
    this.onRetryAll,
    this.onChangeAccess,
    this.onForget,
    this.isForgetting = false,
    this.forgetTooltip =
        'Stop listing this device. Its photos stay on the Quark.',
    super.key,
  });

  /// The device status data to render.
  final BackupStatusDeviceItem device;

  /// Called when the user taps the compact pending chip (for example
  /// `"38 not yet"`). Null renders the chip non-interactive.
  final VoidCallback? onTapPending;

  /// Called by **Back up now** when [BackupStatusDeviceItem.canBackUpNow] is
  /// true. Null hides the button.
  final VoidCallback? onBackUpNow;

  /// Called by **Retry all** when [BackupStatusDeviceItem.canRetryAll] is
  /// true. Null hides the button.
  final VoidCallback? onRetryAll;

  /// Called by **Change which photos** when
  /// [BackupStatusDeviceItem.canChangeAccess] is true. Null hides the button.
  final VoidCallback? onChangeAccess;

  /// Called by **Remove from this list**. Null hides the button.
  final VoidCallback? onForget;

  /// Whether removal is currently in flight, disabling the remove button.
  final bool isForgetting;

  /// What **Remove from this list** says when it is pointed at. The default is
  /// about photos.
  final String forgetTooltip;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final (accent, icon) = switch (device.tone) {
      BackupStatusTone.safe => (
        tokens.success,
        QuarkIcons.check_circle_outline,
      ),
      BackupStatusTone.progress => (
        tokens.primary,
        QuarkIcons.cloud_sync_outlined,
      ),
      BackupStatusTone.warning => (tokens.warning, QuarkIcons.warning_amber),
      BackupStatusTone.error => (tokens.error, QuarkIcons.error_outline),
      BackupStatusTone.info => (tokens.primary, QuarkIcons.info_outline),
      BackupStatusTone.neutral => (
        tokens.mutedForeground,
        QuarkIcons.help_outline,
      ),
    };
    final detail = device.detail;
    final pendingLabel = device.pendingLabel;
    final showBackUp = device.canBackUpNow && onBackUpNow != null;
    final showRetry = device.canRetryAll && onRetryAll != null;
    final showAccess = device.canChangeAccess && onChangeAccess != null;

    return Container(
      key: ValueKey('backup_status_card_${device.id}'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: Color.alphaBlend(accent.withValues(alpha: 0.08), tokens.card),
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingSm,
        children: [
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text(
                device.isThisDevice
                    ? '${device.name} (this device)'
                    : device.name,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: tokens.foreground,
                ),
              ),
              if (pendingLabel != null)
                ActionChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('backup_status_pending_${device.id}'),
                  label: Text(pendingLabel),
                  avatar: Icon(
                    QuarkIcons.backup_outlined,
                    size: 16,
                    color: accent,
                  ),
                  onPressed: onTapPending,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                ),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingSm,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: device.tone == BackupStatusTone.progress
                    ? const QuarkLoader(size: 18)
                    : Icon(icon, size: 20, color: accent),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: tokens.spacingXs,
                  children: [
                    Text(
                      device.headline,
                      key: ValueKey('backup_status_headline_${device.id}'),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: tokens.foreground,
                      ),
                    ),
                    if (detail != null)
                      Text(
                        detail,
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.mutedForeground,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          for (final fact in device.facts)
            Text(fact, style: TextStyle(color: tokens.foreground)),
          if (showBackUp || showRetry || showAccess || onForget != null)
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingXs,
              alignment: WrapAlignment.end,
              children: [
                if (showBackUp)
                  FilledButton.tonal(
                    key: ValueKey('backup_status_back_up_${device.id}'),
                    onPressed: onBackUpNow,
                    child: const Text('Back up now'),
                  ),
                if (showRetry)
                  OutlinedButton(
                    key: ValueKey('backup_status_retry_${device.id}'),
                    onPressed: onRetryAll,
                    child: const Text('Retry all'),
                  ),
                if (showAccess)
                  OutlinedButton(
                    key: ValueKey('backup_status_access_${device.id}'),
                    onPressed: onChangeAccess,
                    child: const Text('Change which photos'),
                  ),
                if (onForget != null)
                  Tooltip(
                    message: forgetTooltip,
                    child: TextButton.icon(
                      key: ValueKey('backup_status_forget_${device.id}'),
                      onPressed: isForgetting ? null : onForget,
                      icon: const Icon(QuarkIcons.delete_outline, size: 18),
                      label: const Text('Remove from this list'),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
