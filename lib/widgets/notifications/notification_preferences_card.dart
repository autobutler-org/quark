import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/widgets/notifications/notification_copy.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings controls for which in-app bell notifications the account
/// receives (#2493, #3717, #5469).
///
/// Groups personal app switches and Quiet Hours under **In-app notifications**
/// (gated to apps granted to the account), and admin operational alerts under
/// **Admin alerts** with the five backup types consolidated behind a single
/// **Backup alerts** switch while preserving the server's per-type wire format.
///
/// Keys: `notification_toggle_<type>` on individual switches,
/// `notification_toggle_backups` on the consolidated backup alerts switch,
/// `notification_quiet_hours_toggle`, `notification_quiet_hours_start`,
/// `notification_quiet_hours_end`, and `notification_preferences_retry`.
class NotificationPreferencesCard extends StatefulWidget {
  /// Creates the control for [controller]'s account.
  const NotificationPreferencesCard({
    required this.controller,
    this.isAdmin = true,
    this.hasCalendar = true,
    this.hasFeeds = true,
    this.hasPhotos = true,
    super.key,
  });

  /// Where the choices are read from and saved through.
  final NotificationsController controller;

  /// Whether the signed-in account is an admin (admin-only notification toggles
  /// stay hidden for non-admin accounts).
  final bool isAdmin;

  /// Whether the signed-in account has access to Calendar.
  final bool hasCalendar;

  /// Whether the signed-in account has access to Feeds.
  final bool hasFeeds;

  /// Whether the signed-in account has access to Photos.
  final bool hasPhotos;

  @override
  State<NotificationPreferencesCard> createState() =>
      _NotificationPreferencesCardState();
}

class _NotificationPreferencesCardState
    extends State<NotificationPreferencesCard> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.loadPreferences());
  }

  Future<void> _toggleQuietHours(bool enabled) async {
    final current = widget.controller.quietHours;
    var start = current.startMinute;
    var end = current.endMinute;
    if (enabled && start == end) {
      start = NotificationQuietHours.defaultStartMinute;
      end = NotificationQuietHours.defaultEndMinute;
    }
    await widget.controller.setQuietHours(
      current.copyWith(
        enabled: enabled,
        startMinute: start,
        endMinute: end,
        utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes.clamp(
          -720,
          840,
        ),
      ),
    );
  }

  Future<void> _pickQuietTime({
    required NotificationQuietHours current,
    required bool isStart,
  }) async {
    final initialMinute = isStart ? current.startMinute : current.endMinute;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: initialMinute ~/ 60,
        minute: initialMinute % 60,
      ),
    );
    if (picked == null || !mounted) return;
    final pickedMinute = picked.hour * 60 + picked.minute;
    var start = isStart ? pickedMinute : current.startMinute;
    var end = isStart ? current.endMinute : pickedMinute;
    if (start == end) {
      end = (start + 60) % 1440;
    }
    await widget.controller.setQuietHours(
      current.copyWith(
        enabled: true,
        startMinute: start,
        endMinute: end,
        utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes.clamp(
          -720,
          840,
        ),
      ),
    );
  }

  Widget _dividedColumn(List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < rows.length; i++) ...[
        if (i > 0) const Divider(height: 1),
        rows[i],
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final personalTypes = [
      if (widget.hasCalendar) NotificationType.calendarReminder,
      if (widget.hasFeeds) NotificationType.feedNewEntries,
      if (widget.hasPhotos) NotificationType.photoComments,
      // Every account has one, whatever apps it holds (#5448).
      NotificationType.accountActivity,
    ];
    final showQuietHours = widget.hasFeeds || widget.hasPhotos;
    final hasInAppSection = personalTypes.isNotEmpty || showQuietHours;
    if (!hasInAppSection && !widget.isAdmin) {
      return const SizedBox.shrink();
    }

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final tokens = QuarkTokens.of(context);
        final error = controller.preferencesError;
        final quietHours = controller.quietHours;
        final localizations = MaterialLocalizations.of(context);
        final startLabel = formatQuietMinute(
          quietHours.startMinute,
          localizations,
        );
        final endLabel = formatQuietMinute(quietHours.endMinute, localizations);

        final errorWidgets = <Widget>[
          if (error != null) ...[
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
            if (!controller.preferencesLoaded)
              TextButton(
                key: const ValueKey('notification_preferences_retry'),
                onPressed: controller.loadPreferences,
                child: const Text('Try again'),
              ),
          ],
        ];

        if (!controller.preferencesLoaded) {
          return QuarkSection(
            title: hasInAppSection ? 'In-app notifications' : 'Admin alerts',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (error == null) const Center(child: QuarkLoader(size: 20)),
                ...errorWidgets,
              ],
            ),
          );
        }

        final inAppRows = <Widget>[
          for (final type in personalTypes)
            SettingsRow.toggle(
              key: ValueKey('notification_toggle_${type.wire}'),
              title: Text(type.settingTitle),
              subtitle: Text(type.settingDescription),
              value: controller.isEnabled(type),
              onChanged: controller.isSaving
                  ? null
                  : (enabled) => controller.setEnabled(type, enabled),
            ),
          if (showQuietHours)
            SettingsRow.toggle(
              key: const ValueKey('notification_quiet_hours_toggle'),
              title: const Text('Quiet hours'),
              subtitle: Text(
                quietHours.enabled
                    ? 'Feeds and photo comments · $startLabel–$endLabel'
                    : 'Pause feed and photo comment alerts.',
              ),
              value: quietHours.enabled,
              onChanged: controller.isSaving ? null : _toggleQuietHours,
            ),
          if (showQuietHours && quietHours.enabled) ...[
            SettingsRow(
              key: const ValueKey('notification_quiet_hours_start'),
              leading: const Icon(QuarkIcons.access_time_outlined),
              title: const Text('Quiet hours start'),
              subtitle: Text(startLabel),
              chevron: true,
              onTap: controller.isSaving
                  ? null
                  : () => _pickQuietTime(current: quietHours, isStart: true),
            ),
            SettingsRow(
              key: const ValueKey('notification_quiet_hours_end'),
              leading: const Icon(QuarkIcons.access_time_outlined),
              title: const Text('Quiet hours end'),
              subtitle: Text(endLabel),
              chevron: true,
              onTap: controller.isSaving
                  ? null
                  : () => _pickQuietTime(current: quietHours, isStart: false),
            ),
          ],
        ];

        final adminRows = <Widget>[
          if (widget.isAdmin) ...[
            SettingsRow.toggle(
              key: const ValueKey('notification_toggle_backups'),
              title: const Text('Backup alerts'),
              subtitle: const Text(
                'Missing, stale, failed, or unconfirmed key.',
              ),
              value: controller.isGroupEnabled(NotificationType.backupTypes),
              onChanged: controller.isSaving
                  ? null
                  : (enabled) => controller.setGroupEnabled(
                      NotificationType.backupTypes,
                      enabled,
                    ),
            ),
            for (final type in const [
              NotificationType.cameraCard,
              NotificationType.oneAdmin,
              NotificationType.householdActivity,
            ])
              SettingsRow.toggle(
                key: ValueKey('notification_toggle_${type.wire}'),
                title: Text(type.settingTitle),
                subtitle: Text(type.settingDescription),
                value: controller.isEnabled(type),
                onChanged: controller.isSaving
                    ? null
                    : (enabled) => controller.setEnabled(type, enabled),
              ),
          ],
        ];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasInAppSection)
              QuarkSection(
                title: 'In-app notifications',
                child: _dividedColumn(inAppRows),
              ),
            if (hasInAppSection && adminRows.isNotEmpty)
              SizedBox(height: tokens.spacingMd),
            if (adminRows.isNotEmpty)
              QuarkSection(
                title: 'Admin alerts',
                child: _dividedColumn(adminRows),
              ),
            ...errorWidgets,
          ],
        );
      },
    );
  }
}
