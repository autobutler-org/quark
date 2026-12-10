import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_tappable.dart';
import '../theme/quark_tokens.dart';

/// A small banner above the Photos grid while some of the phone's photos and
/// videos are not on the Quark yet (#4452). A tap opens the list of them.
///
/// The caller words the [message] ("12 not on the Quark yet") and decides
/// when the banner shows; it takes room whenever it is built.
///
/// Key prefixes: `phone_backup_pending_banner` on the banner.
///
/// ```dart
/// PhoneBackupPendingBanner(
///   message: '12 not on the Quark yet',
///   onTap: () => context.push('/photos/phone-backup/pending'),
/// );
/// ```
class PhoneBackupPendingBanner extends StatelessWidget {
  /// Creates the banner reading [message].
  const PhoneBackupPendingBanner({
    required this.message,
    this.onTap,
    super.key,
  });

  /// What the banner says, in a short line.
  final String message;

  /// Called on a tap. Null leaves the banner inert.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusMd);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: Semantics(
        button: onTap != null,
        child: QuarkTappable(
          key: const ValueKey('phone_backup_pending_banner'),
          onTap: onTap,
          borderRadius: radius,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingSm,
              vertical: tokens.spacingXs,
            ),
            decoration: BoxDecoration(
              color: tokens.card,
              border: Border.all(color: tokens.warning),
              borderRadius: radius,
            ),
            child: Row(
              spacing: tokens.spacingSm,
              children: [
                Icon(
                  QuarkIcons.cloud_sync_outlined,
                  size: 16,
                  color: tokens.warning,
                ),
                Expanded(
                  child: Text(
                    message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: tokens.foreground),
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
    );
  }
}
