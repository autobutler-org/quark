import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../layout/quark_section.dart';
import '../models/calendar_person_color_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_event_editor/event_color_picker.dart';

/// Settings' calendar colors (#4838): each person's name over a row of the
/// event color swatches, theirs checked. An event for one person that nobody
/// gave a color of its own is drawn in that person's.
///
/// List the signed-in person alone, or, for an admin, everyone, the
/// signed-in person first. Names stay in words beside the swatches, so a
/// color is never the only thing telling people apart, and a household of
/// more than six shares colors. Rows stack and the swatches wrap, so it
/// fits a phone at a large text size.
///
/// Key prefixes: `calendar_person_color_<username>` on each person's row,
/// and `event_color_<index>` on the swatches inside it.
///
/// ```dart
/// CalendarPersonColors(
///   people: const [
///     CalendarPersonColorItem(username: 'ada', colorIndex: 0, isYou: true),
///   ],
///   onChanged: (username, index) => controller.setColor(username, index),
/// );
/// ```
class CalendarPersonColors extends StatelessWidget {
  /// Creates the section listing [people].
  const CalendarPersonColors({
    required this.people,
    required this.onChanged,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The people whose color can be changed here, in order.
  final List<CalendarPersonColorItem> people;

  /// Called with a person's username and the color picked for them.
  final void Function(String username, int colorIndex) onChanged;

  /// Whether the people are still loading; shows a loader in their place.
  final bool isLoading;

  /// A sentence saying what went wrong, shown above the rows, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final text = Theme.of(context).textTheme;
    final error = this.error;
    return QuarkSection(
      title: 'Calendar color',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingSm,
        children: [
          Text(
            'Events for one person are drawn in their color, unless someone '
            'picks another. Events for several people or everyone are gray.',
            style: text.bodyMedium?.copyWith(color: tokens.mutedForeground),
          ),
          if (error != null)
            Text(error, style: text.bodyMedium?.copyWith(color: tokens.error)),
          if (isLoading)
            const Center(child: QuarkLoader(size: 20))
          else
            for (final person in people)
              Column(
                key: ValueKey('calendar_person_color_${person.username}'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    person.isYou ? '${person.username} (you)' : person.username,
                    style: text.titleSmall,
                  ),
                  EventColorPicker(
                    value: person.colorIndex,
                    onChanged: (index) => onChanged(person.username, index),
                  ),
                ],
              ),
        ],
      ),
    );
  }
}
