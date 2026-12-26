import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/backup_reminder_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings switch for backup reminders on this phone (#5572): renders
/// [BackupReminderSetting] from [BackupReminderController] and saves each
/// flip through it. Turning them on asks the phone for permission when it
/// does not have it yet.
///
/// App-coupled: the controller talks to the phone. Shown on iOS and Android
/// while signed in, under the shared `PhoneAlertsPermissionBannerSection`,
/// which says when the phone blocks notifications.
///
/// ```dart
/// if (BackupReminderController.instance.isSupported)
///   const BackupReminderSettingSection()
/// ```
class BackupReminderSettingSection extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const BackupReminderSettingSection({this.controller, super.key});

  /// The reminder; [BackupReminderController.instance] when null.
  final BackupReminderController? controller;

  @override
  State<BackupReminderSettingSection> createState() =>
      BackupReminderSettingSectionState();
}

/// The state of [BackupReminderSettingSection]: loads the stored switch once.
class BackupReminderSettingSectionState
    extends State<BackupReminderSettingSection> {
  late final BackupReminderController _controller =
      widget.controller ?? BackupReminderController.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) => BackupReminderSetting(
      enabled: _controller.enabled,
      onChanged: _controller.setEnabled,
    ),
  );
}
