import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Notifications section of Settings (#5470): one dedicated home for
/// phone notification permission status, on-device alerts (calendar reminders,
/// morning summary and backup reminders on mobile), account-wide Chat Do Not Disturb, in-app
/// bell preferences with Quiet Hours, and admin alerts.
class SettingsNotificationsTab extends StatelessWidget {
  /// Creates the Notifications section.
  const SettingsNotificationsTab({
    this.phoneAlertsPermission,
    this.calendarAlerts,
    this.morningSummary,
    this.backupReminder,
    this.chatAlerts,
    this.notifications,
    this.header,
    super.key,
  });

  /// Unified OS notification permission banner on mobile; null off mobile or
  /// while signed out.
  final Widget? phoneAlertsPermission;

  /// On-device calendar alerts switch on mobile (#4845).
  final Widget? calendarAlerts;

  /// On-device morning summary settings on mobile (#4852).
  final Widget? morningSummary;

  /// On-device reminder of a missed phone backup on mobile (#5572).
  final Widget? backupReminder;

  /// Chat alerts section (account-wide Do Not Disturb on all platforms, plus
  /// phone-only delivery note on mobile, #2427, #5469).
  final Widget? chatAlerts;

  /// In-app bell toggles, Quiet Hours, and admin alerts (#2493, #3717, #5469).
  final Widget? notifications;

  /// Shown above the section's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final sectionGap = SizedBox(height: tokens.spacingMd);
    final phoneItems = <Widget>[
      ?calendarAlerts,
      ?morningSummary,
      ?backupReminder,
    ];
    final sections = <Widget>[
      ?header,
      ?phoneAlertsPermission,
      if (phoneItems.isNotEmpty)
        QuarkSection(
          key: const ValueKey('settings_notifications_this_phone'),
          title: 'This phone',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, item) in phoneItems.indexed) ...[
                if (index > 0) const Divider(height: 1),
                item,
              ],
            ],
          ),
        ),
      ?chatAlerts,
      ?notifications,
    ];

    if (sections.isEmpty || (sections.length == 1 && header != null)) {
      return ListView(
        padding: EdgeInsets.all(tokens.spacingMd),
        children: [
          if (header != null) ...[header!, sectionGap],
          Text(
            'Sign in to manage notifications.',
            style: TextStyle(color: tokens.mutedForeground),
          ),
        ],
      );
    }

    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        for (final (index, section) in sections.indexed) ...[
          if (index > 0) sectionGap,
          section,
        ],
      ],
    );
  }
}
