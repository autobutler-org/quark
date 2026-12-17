import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_menu_label.dart';
import '../layout/quark_bar_chip.dart';
import '../layout/quark_bar_menu_button.dart';
import '../theme/quark_tokens.dart';
import 'calendar_event_chip.dart';

/// Whose events the calendar shows: everyone's, the signed-in person's, or,
/// where [people] is offered, one named person's. An event is someone's when
/// it is for them, for everyone, or names nobody and they added it (#4835).
///
/// Three chips, the current one tinted: **Everyone**, **My events**, and a
/// person chip that opens a menu of [people] and reads the chosen name.
/// Leave [people] empty to offer only the first two. A narrow parent scrolls
/// the row sideways rather than overflowing.
///
/// The row doubles as the calendar's legend (#4838): **My events** wears
/// [myColor], and each name in the person menu wears that person's entry in
/// [colors], each an index into
/// `QuarkTokens.eventColors`. Every chip still says whose it is in words, so
/// the colors are never the only cue.
///
/// Key prefixes: `calendar_filter_everyone`, `calendar_filter_mine`,
/// `calendar_filter_people` on the person chip, and
/// `calendar_filter_person_<name>` on each name in its menu.
///
/// ```dart
/// CalendarPersonFilter(
///   mine: filter.mine,
///   person: filter.person,
///   people: household,
///   colors: {'ada': 0, 'sam': 1},
///   myColor: 0,
///   onEveryone: () => setFilter(null),
///   onMine: () => setFilter('me'),
///   onPerson: (name) => setFilter(name),
/// );
/// ```
class CalendarPersonFilter extends StatelessWidget {
  /// Creates the filter row.
  const CalendarPersonFilter({
    required this.mine,
    required this.onEveryone,
    required this.onMine,
    this.person,
    this.people = const [],
    this.onPerson,
    this.colors = const {},
    this.myColor,
    super.key,
  });

  /// Whether only the events for the signed-in person are shown.
  final bool mine;

  /// The one person whose events are shown, or null. Ignored while [mine].
  final String? person;

  /// The names the person chip offers, in order. Empty hides the chip.
  final List<String> people;

  /// Shows everyone's events.
  final VoidCallback onEveryone;

  /// Shows only the events for the signed-in person.
  final VoidCallback onMine;

  /// Shows only the named person's events.
  final ValueChanged<String>? onPerson;

  /// Each person's calendar color by name, an index into
  /// `QuarkTokens.eventColors`. A name it lacks keeps the plain glyph.
  final Map<String, int> colors;

  /// The signed-in person's calendar color, worn by **My events**; null
  /// keeps the plain glyph.
  final int? myColor;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final chosen = mine ? null : person;
    final onPerson = this.onPerson;
    final myColor = this.myColor;
    Color? colorOf(String? name) => switch (colors[name]) {
      final index? => eventColor(tokens, index),
      null => null,
    };

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: tokens.spacingSm,
        children: [
          QuarkBarChip(
            key: const ValueKey('calendar_filter_everyone'),
            icon: QuarkIcons.group_outlined,
            label: 'Everyone',
            keepLabel: true,
            active: !mine && chosen == null,
            onPressed: onEveryone,
          ),
          QuarkBarChip(
            key: const ValueKey('calendar_filter_mine'),
            icon: QuarkIcons.person_outline,
            label: 'My events',
            keepLabel: true,
            iconColor: myColor == null ? null : eventColor(tokens, myColor),
            active: mine,
            onPressed: onMine,
          ),
          if (people.isNotEmpty && onPerson != null)
            QuarkBarMenuButton(
              buttonKey: const ValueKey('calendar_filter_people'),
              icon: QuarkIcons.expand_more,
              label: chosen ?? 'Person',
              tooltip: 'Show one person\'s events',
              keepLabel: true,
              selected: chosen != null,
              menuChildren: [
                for (final name in people)
                  MenuItemButton(
                    key: ValueKey('calendar_filter_person_$name'),
                    onPressed: () => onPerson(name),
                    child: quarkMenuLabel(
                      leading: Icon(
                        name == chosen
                            ? QuarkIcons.check
                            : QuarkIcons.person_outline,
                        color: colorOf(name),
                      ),
                      label: Text(name),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
