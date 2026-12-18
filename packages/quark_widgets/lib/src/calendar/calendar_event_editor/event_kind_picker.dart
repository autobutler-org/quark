import 'package:material_ui/material_ui.dart';

import '../../models/calendar_event_kind.dart';
import 'repeat_choice_chip.dart';

/// Lets a person pick whether a new calendar entry is an ordinary **Event**, a
/// **Birthday**, or an **Anniversary** (#4820). Wraps cleanly on narrow
/// viewports and at large text sizes.
///
/// Key prefixes: `event_kind_event`, `event_kind_birthday`,
/// `event_kind_anniversary`.
class EventKindPicker extends StatelessWidget {
  /// Creates the picker showing [value].
  const EventKindPicker({
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// The selected kind.
  final CalendarEventKind value;

  /// Called when another kind chip is tapped.
  final ValueChanged<CalendarEventKind> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        RepeatChoiceChip(
          chipKey: const ValueKey('event_kind_event'),
          label: 'Event',
          selected: value == CalendarEventKind.event,
          onSelected: () => onChanged(CalendarEventKind.event),
        ),
        RepeatChoiceChip(
          chipKey: const ValueKey('event_kind_birthday'),
          label: 'Birthday',
          selected: value == CalendarEventKind.birthday,
          onSelected: () => onChanged(CalendarEventKind.birthday),
        ),
        RepeatChoiceChip(
          chipKey: const ValueKey('event_kind_anniversary'),
          label: 'Anniversary',
          selected: value == CalendarEventKind.anniversary,
          onSelected: () => onChanged(CalendarEventKind.anniversary),
        ),
      ],
    );
  }
}
