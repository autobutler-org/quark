import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/notifications/notification_copy.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The account's notifications, as the sheet behind the app bar's bell shows
/// them (#2493): one row per notification, each opening the page that deals
/// with it.
///
/// Rebuilds as [controller] changes. Until the first answer it shows a
/// loader, or the failure with a way to try again. After that the rows stay
/// up while a refresh runs, and a list that came back empty says so. Under
/// the rows a line says where the reminders are switched off.
///
/// Keys: `notification_tile_<type>` on each row, where `<type>` is the
/// type as the API spells it (`notification_tile_backup_due`); a calendar
/// reminder's adds its event id and start in milliseconds since the epoch
/// (`notification_tile_calendar_reminder_12_1772971200000`), a photo
/// comments one adds its album id (`notification_tile_photo_comments_7`), and
/// `notifications_retry`.
class NotificationsList extends StatelessWidget {
  /// Creates the list of [controller]'s notifications.
  const NotificationsList({
    required this.controller,
    required this.onOpen,
    super.key,
  });

  /// Where the notifications come from.
  final NotificationsController controller;

  /// Called with the notification the user tapped, to close the sheet and
  /// open its link.
  final ValueChanged<AppNotification> onOpen;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final tokens = QuarkTokens.of(context);
        final notifications = controller.notifications;
        final error = controller.error;
        if (!controller.hasLoaded) {
          return Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.spacingLg),
            child: error == null
                ? const Center(child: QuarkLoader())
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(error, textAlign: TextAlign.center),
                      SizedBox(height: tokens.spacingMd),
                      OutlinedButton(
                        key: const ValueKey('notifications_retry'),
                        onPressed: controller.load,
                        child: const Text('Try again'),
                      ),
                    ],
                  ),
          );
        }
        if (notifications.isEmpty) {
          return const EmptyStateWidget(
            icon: QuarkIcons.notifications_outlined,
            headline: "You're all caught up",
            subtext: 'Reminders from this Quark show up here.',
          );
        }
        final localizations = MaterialLocalizations.of(context);
        final now = controller.now;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final notification in notifications)
              ListTile(
                key: ValueKey(switch (notification) {
                  AppNotification(
                    type: NotificationType.feedNewEntries,
                    digest: true,
                  ) =>
                    'notification_tile_${notification.type.wire}_digest',
                  AppNotification(
                    type: NotificationType.calendarReminder,
                    :final eventId,
                    :final startsAt,
                  ) =>
                    'notification_tile_${notification.type.wire}_${eventId}_'
                        '${startsAt?.millisecondsSinceEpoch}',
                  AppNotification(
                    type: NotificationType.photoComments,
                    :final albumId,
                  ) =>
                    'notification_tile_${notification.type.wire}_$albumId',
                  _ => 'notification_tile_${notification.type.wire}',
                }),
                contentPadding: EdgeInsets.zero,
                leading: Icon(switch (notification.type) {
                  NotificationType.feedNewEntries => QuarkIcons.rss_feed,
                  NotificationType.calendarReminder =>
                    QuarkIcons.calendar_month_outlined,
                  NotificationType.oneAdmin => QuarkIcons.shield_outlined,
                  NotificationType.backupKeyUnconfirmed => QuarkIcons.key,
                  NotificationType.photoComments => QuarkIcons.forum_outlined,
                  NotificationType.accountActivity ||
                  NotificationType.householdActivity =>
                    QuarkIcons.person_outline,
                  _ => QuarkIcons.backup_outlined,
                }),
                title: Text(notification.headline(now)),
                subtitle: Text(
                  notification.body(
                    localizations,
                    self: AppSettings.instance.username,
                  ),
                ),
                trailing: const Icon(QuarkIcons.chevron_right),
                onTap: () {
                  if (notification.type == NotificationType.feedNewEntries) {
                    unawaited(
                      controller.dismissFeedNotifications(
                        feedId: notification.feedId,
                      ),
                    );
                  }
                  onOpen(notification);
                },
              ),
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingSm),
              child: Text(
                'Manage notifications in Settings → Notifications.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
