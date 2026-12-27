import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Compact personal **Show holidays** switch pinned under `AgendaWeekStrip` in
/// `CalendarAgendaList` (#4887).
///
/// Shown only when the household has at least one holiday country or calendar
/// enabled, letting anyone hide or show holidays right from the agenda without
/// leaving Calendar.
///
/// Key prefixes: `calendar_agenda_show_holidays`.
class HolidayAgendaToggle extends StatelessWidget {
  /// Creates the agenda's holiday visibility toggle.
  const HolidayAgendaToggle({
    required this.showHolidays,
    required this.onChanged,
    super.key,
  });

  /// Whether holidays are currently shown for the signed-in person.
  final bool showHolidays;

  /// Called when the switch or row is toggled.
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: const ValueKey('calendar_agenda_show_holidays'),
          onTap: () => onChanged(!showHolidays),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingXs / 2,
            ),
            child: Row(
              children: [
                Icon(
                  QuarkIcons.calendar_today_outlined,
                  size: 16,
                  color: tokens.holidayForeground,
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Text(
                    'Show holidays',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: tokens.secondaryForeground,
                    ),
                  ),
                ),
                Switch.adaptive(
                  value: showHolidays,
                  onChanged: onChanged,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
