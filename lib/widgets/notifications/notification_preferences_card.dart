import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/widgets/notifications/notification_copy.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings control for which notifications the account receives
/// (#2493, #3717): a heading over one switch per eligible [NotificationType]
/// plus a Quiet Hours toggle and time-range picker for feed notifications.
///
/// It asks [controller] to read the account's choices when it first shows.
/// Until they arrive it shows a loader, or the failure with a way to try
/// again. A switch flips at once and flips back, with the reason under the
/// switches, if the Quark refuses the save. The controls are disabled while a
/// save is in flight.
///
/// Keys: `notification_toggle_<type>` on each switch, where `<type>` is
/// the type as the API spells it (`notification_toggle_backup_due`),
/// `notification_quiet_hours_toggle`, `notification_quiet_hours_start`,
/// `notification_quiet_hours_end`, and `notification_preferences_retry`.
class NotificationPreferencesCard extends StatefulWidget {
  /// Creates the control for [controller]'s account.
  const NotificationPreferencesCard({
    required this.controller,
    this.isAdmin = true,
    super.key,
  });

  /// Where the choices are read from and saved through.
  final NotificationsController controller;

  /// Whether the signed-in account is an admin (admin-only notification toggles
  /// stay hidden for non-admin accounts).
  final bool isAdmin;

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

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final visibleTypes = [
      for (final type in NotificationType.values)
        if (widget.isAdmin || !type.adminOnly) type,
    ];
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final error = controller.preferencesError;
        final quietHours = controller.quietHours;
        final localizations = MaterialLocalizations.of(context);
        final startLabel = formatQuietMinute(
          quietHours.startMinute,
          localizations,
        );
        final endLabel = formatQuietMinute(quietHours.endMinute, localizations);

        return QuarkSection(
          title: 'Notifications',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (controller.preferencesLoaded)
                Column(
                  children: [
                    for (var i = 0; i < visibleTypes.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      SettingsRow.toggle(
                        key: ValueKey(
                          'notification_toggle_${visibleTypes[i].wire}',
                        ),
                        title: Text(visibleTypes[i].settingTitle),
                        subtitle: Text(visibleTypes[i].settingDescription),
                        value: controller.isEnabled(visibleTypes[i]),
                        onChanged: controller.isSaving
                            ? null
                            : (enabled) => controller.setEnabled(
                                visibleTypes[i],
                                enabled,
                              ),
                      ),
                    ],
                    if (visibleTypes.isNotEmpty) const Divider(height: 1),
                    SettingsRow.toggle(
                      key: const ValueKey('notification_quiet_hours_toggle'),
                      title: const Text('Quiet hours'),
                      subtitle: Text(
                        quietHours.enabled
                            ? 'Silence feed notifications from $startLabel to $endLabel.'
                            : 'Silence new feed notifications during set hours.',
                      ),
                      value: quietHours.enabled,
                      onChanged: controller.isSaving ? null : _toggleQuietHours,
                    ),
                    if (quietHours.enabled) ...[
                      const Divider(height: 1),
                      SettingsRow(
                        key: const ValueKey('notification_quiet_hours_start'),
                        leading: const Icon(QuarkIcons.access_time_outlined),
                        title: const Text('Quiet hours start'),
                        subtitle: Text(startLabel),
                        chevron: true,
                        onTap: controller.isSaving
                            ? null
                            : () => _pickQuietTime(
                                current: quietHours,
                                isStart: true,
                              ),
                      ),
                      const Divider(height: 1),
                      SettingsRow(
                        key: const ValueKey('notification_quiet_hours_end'),
                        leading: const Icon(QuarkIcons.access_time_outlined),
                        title: const Text('Quiet hours end'),
                        subtitle: Text(endLabel),
                        chevron: true,
                        onTap: controller.isSaving
                            ? null
                            : () => _pickQuietTime(
                                current: quietHours,
                                isStart: false,
                              ),
                      ),
                    ],
                  ],
                )
              else if (error == null)
                const Center(child: QuarkLoader(size: 20)),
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
            ],
          ),
        );
      },
    );
  }
}
