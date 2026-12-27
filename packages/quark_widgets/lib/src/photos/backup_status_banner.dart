import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../core/quark_tappable.dart';
import '../models/backup_status_device_item.dart';
import '../theme/quark_tokens.dart';

/// Compact one-line status strip showing whether this phone's photos are safe
/// on the Quark (`"All 4,212 photos on this phone are safe · 2 hours ago"`)
/// and an optional tappable pending chip (`"38 not yet"`) (#3701).
///
/// Key prefixes: `backup_status_banner` on the tappable row,
/// `backup_status_banner_headline` on the status text, and
/// `backup_status_banner_pending` on the compact pending chip.
///
/// ```dart
/// BackupStatusBanner(
///   headline: 'All 4,212 photos on this phone are safe · 2 hours ago',
///   tone: BackupStatusTone.safe,
///   onTap: () {},
/// );
/// ```
class BackupStatusBanner extends StatelessWidget {
  /// Creates a compact backup status banner.
  const BackupStatusBanner({
    required this.headline,
    required this.tone,
    this.pendingLabel,
    this.onTap,
    this.onTapPending,
    super.key,
  });

  /// Plain-English summary shown on the banner.
  final String headline;

  /// Visual tone for the leading indicator and accent color.
  final BackupStatusTone tone;

  /// Optional compact chip label such as `"38 not yet"`.
  final String? pendingLabel;

  /// Called when the banner row itself is tapped.
  final VoidCallback? onTap;

  /// Called when the compact [pendingLabel] chip is tapped.
  final VoidCallback? onTapPending;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final accent = switch (tone) {
      BackupStatusTone.safe => tokens.success,
      BackupStatusTone.progress => tokens.primary,
      BackupStatusTone.warning => tokens.warning,
      BackupStatusTone.error => tokens.error,
      BackupStatusTone.info => tokens.primary,
      BackupStatusTone.neutral => tokens.mutedForeground,
    };
    final icon = switch (tone) {
      BackupStatusTone.safe => QuarkIcons.check_circle_outline,
      BackupStatusTone.progress => QuarkIcons.cloud_sync_outlined,
      BackupStatusTone.warning => QuarkIcons.warning_amber,
      BackupStatusTone.error => QuarkIcons.error_outline,
      BackupStatusTone.info => QuarkIcons.info_outline,
      BackupStatusTone.neutral => QuarkIcons.help_outline,
    };

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          Expanded(
            child: Semantics(
              button: onTap != null,
              child: QuarkTappable(
                key: const ValueKey('backup_status_banner'),
                onTap: onTap,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
                    child: Row(
                      spacing: tokens.spacingSm,
                      children: [
                        if (tone == BackupStatusTone.progress)
                          const QuarkLoader(size: 16)
                        else
                          Icon(icon, size: 18, color: accent),
                        Expanded(
                          child: Text(
                            headline,
                            key: const ValueKey(
                              'backup_status_banner_headline',
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: tone == BackupStatusTone.error
                                      ? tokens.error
                                      : tokens.foreground,
                                ),
                          ),
                        ),
                        if (onTap != null)
                          Icon(
                            QuarkIcons.chevron_right,
                            size: 16,
                            color: tokens.mutedForeground,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (pendingLabel != null)
            ActionChip(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: const ValueKey('backup_status_banner_pending'),
              label: Text(pendingLabel!),
              onPressed: onTapPending ?? onTap,
              materialTapTargetSize: MaterialTapTargetSize.padded,
            ),
        ],
      ),
    );
  }
}
