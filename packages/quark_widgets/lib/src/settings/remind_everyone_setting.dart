import 'package:material_ui/material_ui.dart';

import '../layout/quark_section.dart';
import 'settings_row.dart';

/// The Settings section with the switch **Also remind me about everyone
/// else's events** (#4857). A calendar reminder goes to the people its event
/// is for; with this on, the account is reminded of every event, in the
/// notifications bell, on its phone and in its morning summary. A shared
/// photo frame still shows only the person's own. Off until turned on.
///
/// The value is the caller's, [enabled] in and [onChanged] out. A null
/// [onChanged] disables the switch, as while the value loads.
///
/// Keys: `settings_remind_everyone` on the switch row.
///
/// ```dart
/// RemindEveryoneSetting(
///   enabled: reminders.remindEveryone,
///   onChanged: reminders.setRemindEveryone,
/// )
/// ```
class RemindEveryoneSetting extends StatelessWidget {
  /// Creates the section showing [enabled].
  const RemindEveryoneSetting({
    required this.enabled,
    this.onChanged,
    super.key,
  });

  /// Whether the account is reminded of everyone's events.
  final bool enabled;

  /// Called with the new value when the switch is flipped. Null disables it.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return QuarkSection(
      title: "Everyone's reminders",
      child: SettingsRow.toggle(
        key: const ValueKey('settings_remind_everyone'),
        title: const Text("Also remind me about everyone else's events"),
        subtitle: const Text(
          'A reminder goes to the people its event is for. Turn this on to '
          'be reminded of the rest of the household\'s events too.',
        ),
        value: enabled,
        onChanged: onChanged,
      ),
    );
  }
}
