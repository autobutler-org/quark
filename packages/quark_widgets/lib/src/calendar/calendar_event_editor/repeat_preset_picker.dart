import 'package:material_ui/material_ui.dart';

import '../../models/calendar_event_draft.dart';
import '../../models/calendar_repeat.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_labels.dart';
import 'repeat_choice_chip.dart';
import 'repeat_custom_panel.dart';

/// Plain-English repeat choices as wrapping chips, with an inline **Custom**
/// step and a plain-English summary sentence beneath ("Every 2 weeks on
/// Tuesday and Thursday until Oct 31, 2026.") (#4815).
///
/// An event whose repeat schedule this build does not understand
/// ([CalendarRepeat.unknown]) shows a read-only notice instead of editable
/// choices so saving can never silently drop its schedule.
///
/// Key prefixes: `event_repeat_none`, `event_repeat_daily`,
/// `event_repeat_weekly`, `event_repeat_biweekly`, `event_repeat_monthly`,
/// `event_repeat_yearly`, `event_repeat_custom`, `event_repeat_summary`,
/// `event_repeat_unknown`, and `RepeatCustomPanel`'s keys.
class RepeatPresetPicker extends StatelessWidget {
  /// Creates the picker showing the repeat fields of a draft.
  const RepeatPresetPicker({
    required this.value,
    required this.start,
    required this.onPresetSelected,
    required this.onCustomSelected,
    required this.onIntervalChanged,
    required this.onUnitChanged,
    required this.onWeekdayToggled,
    required this.onMonthlyByChanged,
    this.interval = 1,
    this.weekdays = const [],
    this.monthlyBy = CalendarMonthlyBy.date,
    this.until,
    this.customOpen = false,
    super.key,
  });

  /// The chosen repeat cadence.
  final CalendarRepeat value;

  /// How many periods pass between repeats, 1 to 99.
  final int interval;

  /// Chosen weekdays (`DateTime.monday`..`DateTime.sunday`) for weekly repeats.
  final List<int> weekdays;

  /// How a monthly repeat picks its day in each month.
  final CalendarMonthlyBy monthlyBy;

  /// The first occurrence, which names the weekday or date the summary shows.
  final DateTime start;

  /// The last date it repeats on, or null for forever.
  final DateTime? until;

  /// Whether the inline Custom controls are expanded.
  final bool customOpen;

  /// Called when one of the six quick choices is tapped.
  final void Function(CalendarRepeat repeat, int interval) onPresetSelected;

  /// Called when **Custom** is tapped.
  final VoidCallback onCustomSelected;

  /// Called when the custom repeat count changes.
  final ValueChanged<int> onIntervalChanged;

  /// Called when the custom cadence unit changes.
  final ValueChanged<CalendarRepeat> onUnitChanged;

  /// Called when a custom weekday chip is toggled.
  final ValueChanged<int> onWeekdayToggled;

  /// Called when the custom monthly choice changes.
  final ValueChanged<CalendarMonthlyBy> onMonthlyByChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    if (value == CalendarRepeat.unknown) {
      return Container(
        key: const ValueKey('event_repeat_unknown'),
        padding: EdgeInsets.all(tokens.spacingSm + tokens.spacingXs),
        decoration: BoxDecoration(
          color: tokens.sidebar,
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          border: Border.all(color: tokens.border),
        ),
        child: Text(
          "This event repeats in a way this version can't edit. "
          'Update Quark to change it.',
          style: TextStyle(fontSize: 13, color: tokens.secondaryForeground),
        ),
      );
    }

    final n = interval.clamp(1, CalendarEventDraft.maxRepeatInterval);
    final canonicalDays = CalendarEventDraft.canonicalWeekdays(weekdays);
    final singleStartDay =
        canonicalDays.isEmpty ||
        (canonicalDays.length == 1 && canonicalDays.first == start.weekday);
    final showCustom = customOpen;
    final help = value == CalendarRepeat.none
        ? ''
        : CalendarLabels.repeatSentence(
            value,
            start,
            interval: n,
            weekdays: canonicalDays,
            monthlyBy: monthlyBy,
            until: until,
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            RepeatChoiceChip(
              chipKey: const ValueKey('event_repeat_none'),
              label: 'Does not repeat',
              selected: !showCustom && value == CalendarRepeat.none,
              onSelected: () => onPresetSelected(CalendarRepeat.none, 1),
            ),
            RepeatChoiceChip(
              chipKey: const ValueKey('event_repeat_daily'),
              label: 'Every day',
              selected: !showCustom && value == CalendarRepeat.daily && n == 1,
              onSelected: () => onPresetSelected(CalendarRepeat.daily, 1),
            ),
            RepeatChoiceChip(
              chipKey: const ValueKey('event_repeat_weekly'),
              label: 'Every week',
              selected:
                  !showCustom &&
                  value == CalendarRepeat.weekly &&
                  n == 1 &&
                  singleStartDay,
              onSelected: () => onPresetSelected(CalendarRepeat.weekly, 1),
            ),
            RepeatChoiceChip(
              chipKey: const ValueKey('event_repeat_biweekly'),
              label: 'Every 2 weeks',
              selected:
                  !showCustom &&
                  value == CalendarRepeat.weekly &&
                  n == 2 &&
                  singleStartDay,
              onSelected: () => onPresetSelected(CalendarRepeat.weekly, 2),
            ),
            RepeatChoiceChip(
              chipKey: const ValueKey('event_repeat_monthly'),
              label: 'Every month',
              selected:
                  !showCustom &&
                  value == CalendarRepeat.monthly &&
                  n == 1 &&
                  monthlyBy == CalendarMonthlyBy.date,
              onSelected: () => onPresetSelected(CalendarRepeat.monthly, 1),
            ),
            RepeatChoiceChip(
              chipKey: const ValueKey('event_repeat_yearly'),
              label: 'Every year',
              selected: !showCustom && value == CalendarRepeat.yearly && n == 1,
              onSelected: () => onPresetSelected(CalendarRepeat.yearly, 1),
            ),
            RepeatChoiceChip(
              chipKey: const ValueKey('event_repeat_custom'),
              label: 'Custom',
              selected: showCustom,
              onSelected: onCustomSelected,
            ),
          ],
        ),
        if (showCustom)
          RepeatCustomPanel(
            unit: value == CalendarRepeat.none ? CalendarRepeat.weekly : value,
            interval: n,
            weekdays: canonicalDays,
            monthlyBy: monthlyBy,
            start: start,
            onIntervalChanged: onIntervalChanged,
            onUnitChanged: onUnitChanged,
            onWeekdayToggled: onWeekdayToggled,
            onMonthlyByChanged: onMonthlyByChanged,
          ),
        if (help.isNotEmpty)
          Text(
            help,
            key: const ValueKey('event_repeat_summary'),
            style: TextStyle(fontSize: 12, color: tokens.secondaryForeground),
          ),
      ],
    );
  }
}
