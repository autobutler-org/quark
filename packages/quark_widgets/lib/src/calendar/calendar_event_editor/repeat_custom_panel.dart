import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_icon_button.dart';
import '../../layout/quark_stepper.dart';
import '../../models/calendar_event_draft.dart';
import '../../models/calendar_repeat.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_dates.dart';
import '../calendar_labels.dart';
import 'repeat_choice_chip.dart';
import 'repeat_weekday_chip.dart';

/// The inline custom step opened by choosing **Custom** in `RepeatPresetPicker`
/// (#4815): "Every [N] [days / weeks / months / years]", weekday chips when
/// repeating weekly, and "on day …" / "on the second Tuesday" (plus "on the
/// last …" when applicable) when repeating monthly.
///
/// Key prefixes: `event_repeat_every_less`, `event_repeat_every_value`,
/// `event_repeat_every_more`, `event_repeat_unit_<daily|weekly|monthly|yearly>`,
/// `event_repeat_weekday_<mon..sun>`, `event_repeat_monthly_date`,
/// `event_repeat_monthly_weekday`, `event_repeat_monthly_last_weekday`.
class RepeatCustomPanel extends StatelessWidget {
  /// Creates the custom repeat controls for the current schedule.
  const RepeatCustomPanel({
    required this.unit,
    required this.interval,
    required this.weekdays,
    required this.monthlyBy,
    required this.start,
    required this.onIntervalChanged,
    required this.onUnitChanged,
    required this.onWeekdayToggled,
    required this.onMonthlyByChanged,
    super.key,
  });

  /// The repeating cadence (`daily`, `weekly`, `monthly`, or `yearly`).
  final CalendarRepeat unit;

  /// How many units pass between repeats, 1 to 99.
  final int interval;

  /// Chosen weekdays (`DateTime.monday`..`DateTime.sunday`) for weekly repeats;
  /// empty highlights [start]'s weekday.
  final List<int> weekdays;

  /// How a monthly repeat chooses its day in each month.
  final CalendarMonthlyBy monthlyBy;

  /// The event's first date, which names the weekday and monthly day choices.
  final DateTime start;

  /// Called when the repeat count changes.
  final ValueChanged<int> onIntervalChanged;

  /// Called when the cadence unit changes.
  final ValueChanged<CalendarRepeat> onUnitChanged;

  /// Called with a weekday (`DateTime.monday`..`DateTime.sunday`) when toggled.
  final ValueChanged<int> onWeekdayToggled;

  /// Called when the monthly day choice changes.
  final ValueChanged<CalendarMonthlyBy> onMonthlyByChanged;

  static const List<CalendarRepeat> _units = [
    CalendarRepeat.daily,
    CalendarRepeat.weekly,
    CalendarRepeat.monthly,
    CalendarRepeat.yearly,
  ];

  static const List<int> _allWeekdays = [
    DateTime.monday,
    DateTime.tuesday,
    DateTime.wednesday,
    DateTime.thursday,
    DateTime.friday,
    DateTime.saturday,
    DateTime.sunday,
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final n = interval.clamp(1, CalendarEventDraft.maxRepeatInterval);
    final activeWeekdays = weekdays.isEmpty ? [start.weekday] : weekdays;
    final showLastWeekday =
        CalendarDates.isLastWeekdayOfMonth(start) ||
        monthlyBy == CalendarMonthlyBy.lastWeekday;

    return Container(
      padding: EdgeInsets.all(tokens.spacingSm + tokens.spacingXs),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingSm,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            children: [
              Text(
                'Every',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: tokens.foreground,
                ),
              ),
              QuarkStepper(
                value: '$n',
                valueKey: const ValueKey('event_repeat_every_value'),
                semanticsLabel:
                    'Every $n ${CalendarLabels.repeatUnit(unit, n)}',
                decrease: QuarkBarIconButton(
                  key: const ValueKey('event_repeat_every_less'),
                  icon: QuarkIcons.remove,
                  tooltip: 'Fewer',
                  onPressed: n > 1 ? () => onIntervalChanged(n - 1) : null,
                ),
                increase: QuarkBarIconButton(
                  key: const ValueKey('event_repeat_every_more'),
                  icon: QuarkIcons.add,
                  tooltip: 'More',
                  onPressed: n < CalendarEventDraft.maxRepeatInterval
                      ? () => onIntervalChanged(n + 1)
                      : null,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final candidate in _units)
                RepeatChoiceChip(
                  chipKey: ValueKey('event_repeat_unit_${candidate.name}'),
                  label: CalendarLabels.repeatUnit(candidate, n),
                  selected: unit == candidate,
                  onSelected: () => onUnitChanged(candidate),
                ),
            ],
          ),
          if (unit == CalendarRepeat.weekly) ...[
            Text(
              'On',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: tokens.secondaryForeground,
              ),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final wd in _allWeekdays)
                  RepeatWeekdayChip(
                    weekday: wd,
                    selected: activeWeekdays.contains(wd),
                    onToggled: () => onWeekdayToggled(wd),
                  ),
              ],
            ),
          ],
          if (unit == CalendarRepeat.monthly)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                RepeatChoiceChip(
                  chipKey: const ValueKey('event_repeat_monthly_date'),
                  label: CalendarLabels.repeatMonthlyChoice(
                    CalendarMonthlyBy.date,
                    start,
                  ),
                  selected: monthlyBy == CalendarMonthlyBy.date,
                  onSelected: () => onMonthlyByChanged(CalendarMonthlyBy.date),
                ),
                RepeatChoiceChip(
                  chipKey: const ValueKey('event_repeat_monthly_weekday'),
                  label: CalendarLabels.repeatMonthlyChoice(
                    CalendarMonthlyBy.weekday,
                    start,
                  ),
                  selected: monthlyBy == CalendarMonthlyBy.weekday,
                  onSelected: () =>
                      onMonthlyByChanged(CalendarMonthlyBy.weekday),
                ),
                if (showLastWeekday)
                  RepeatChoiceChip(
                    chipKey: const ValueKey(
                      'event_repeat_monthly_last_weekday',
                    ),
                    label: CalendarLabels.repeatMonthlyChoice(
                      CalendarMonthlyBy.lastWeekday,
                      start,
                    ),
                    selected: monthlyBy == CalendarMonthlyBy.lastWeekday,
                    onSelected: () =>
                        onMonthlyByChanged(CalendarMonthlyBy.lastWeekday),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
