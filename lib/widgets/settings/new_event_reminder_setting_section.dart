import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/new_event_reminders_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings choices of the account's calendar reminders: the reminder a
/// new event starts with (#4850) and whether it is reminded of everyone's
/// events (#4857). Reads the account's choices and saves each pick through
/// [NewEventRemindersController], and renders `NewEventReminderSetting` and
/// `RemindEveryoneSetting` with the error under them when a load or save
/// fails.
///
/// App-coupled: the controller calls the Quark. Shown while signed in, since
/// the choice belongs to the account.
///
/// Key: `settings_new_event_reminder_error` on the error line.
///
/// ```dart
/// if (signedIn) const NewEventReminderSettingSection()
/// ```
class NewEventReminderSettingSection extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const NewEventReminderSettingSection({this.controller, super.key});

  /// The setting; a new [NewEventRemindersController] when null.
  final NewEventRemindersController? controller;

  @override
  State<NewEventReminderSettingSection> createState() =>
      NewEventReminderSettingSectionState();
}

/// The state of [NewEventReminderSettingSection]: the controller it made, if
/// it made one.
class NewEventReminderSettingSectionState
    extends State<NewEventReminderSettingSection> {
  late final NewEventRemindersController _controller =
      widget.controller ?? NewEventRemindersController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final error = c.error;
        final editable = c.hasLoaded && !c.isSaving;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NewEventReminderSetting(
              timed: c.value.timed,
              allDay: c.value.allDay,
              onTimedChanged: editable ? c.setTimed : null,
              onAllDayChanged: editable ? c.setAllDay : null,
            ),
            SizedBox(height: QuarkTokens.of(context).spacingMd),
            RemindEveryoneSetting(
              enabled: c.remindEveryone,
              onChanged: editable ? c.setRemindEveryone : null,
            ),
            if (error != null)
              Text(
                error,
                key: const ValueKey('settings_new_event_reminder_error'),
                style: TextStyle(color: QuarkTokens.of(context).error),
              ),
          ],
        );
      },
    );
  }
}
