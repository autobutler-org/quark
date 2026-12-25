import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Unified phone-notification permission banner shown once above on-device
/// alert toggles (#5469).
///
/// iOS and Android grant notification permission once per app, so calendar
/// alerts, the morning summary, and chat alerts share this single status and
/// action instead of repeating per-feature permission explanations.
///
/// When [blocked] is false and [onAllow] is provided, the banner offers an
/// `Allow notifications` action (`settings_phone_alerts_allow`). When
/// [blocked] is true, it shows a single notice (`settings_phone_alerts_blocked`)
/// directing the user to allow notifications in the phone's settings.
///
/// ```dart
/// PhoneAlertsPermissionBanner(
///   blocked: permission.isBlocked,
///   onAllow: permission.isBlocked ? null : permission.requestPermission,
/// )
/// ```
class PhoneAlertsPermissionBanner extends StatelessWidget {
  /// Creates the phone notification permission banner.
  const PhoneAlertsPermissionBanner({
    required this.blocked,
    this.onAllow,
    super.key,
  });

  /// Whether the phone has denied notification permission after asking.
  final bool blocked;

  /// Called when the user taps Allow notifications while not yet blocked.
  final VoidCallback? onAllow;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final onAllow = this.onAllow;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              blocked
                  ? QuarkIcons.notifications_off_outlined
                  : QuarkIcons.notifications_outlined,
              color: blocked ? tokens.warning : tokens.mutedForeground,
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    blocked
                        ? 'Phone notifications are off'
                        : 'Allow phone notifications',
                    style: theme.textTheme.titleSmall,
                  ),
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    blocked
                        ? "Allow notifications for Quark in your phone's "
                              'settings to receive calendar, morning summary, '
                              'and chat alerts.'
                        : 'Required for calendar reminders, morning summaries, '
                              'and chat alerts on this phone.',
                    key: ValueKey(
                      blocked
                          ? 'settings_phone_alerts_blocked'
                          : 'settings_phone_alerts_prompt',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.mutedForeground,
                    ),
                  ),
                  if (!blocked && onAllow != null) ...[
                    SizedBox(height: tokens.spacingSm),
                    OutlinedButton(
                      key: const ValueKey('settings_phone_alerts_allow'),
                      onPressed: onAllow,
                      child: const Text('Allow notifications'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
