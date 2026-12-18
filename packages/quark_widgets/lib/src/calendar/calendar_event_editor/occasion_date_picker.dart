import 'package:material_ui/material_ui.dart';

import '../../core/quark_dropdown_field.dart';
import '../../models/calendar_event_kind.dart';
import '../calendar_dates.dart';
import '../calendar_labels.dart';

/// Month and day dropdowns for a birthday or anniversary (#4820), keeping the
/// year separate and optional. February always offers 1..29 so February 29 can
/// be picked with or without a birth year.
///
/// Key prefixes: `event_occasion_month`, `event_occasion_day`.
class OccasionDatePicker extends StatelessWidget {
  /// Creates the month and day dropdowns showing [month] (1..12) and [day].
  const OccasionDatePicker({
    required this.month,
    required this.day,
    required this.onChanged,
    super.key,
  });

  /// Selected month, 1 (January) through 12 (December).
  final int month;

  /// Selected day of [month], 1 through the month's maximum day (29 for
  /// February).
  final int day;

  /// Called with `(month, day)` when either dropdown changes.
  final void Function(int month, int day) onChanged;

  @override
  Widget build(BuildContext context) {
    final maxDay = CalendarDates.daysInMonth(CalendarEventKind.noYear, month);
    final effectiveDay = day.clamp(1, maxDay);

    return Row(
      spacing: 8,
      children: [
        Expanded(
          flex: 3,
          child: Semantics(
            label: 'Month',
            child: KeyedSubtree(
              key: ValueKey(('month', month)),
              child: QuarkDropdownField<int>(
                key: const ValueKey('event_occasion_month'),
                initialValue: month,
                items: [
                  for (var m = 1; m <= 12; m++)
                    DropdownMenuItem(
                      value: m,
                      child: Text(
                        CalendarLabels.month(m),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (next) {
                  if (next != null) onChanged(next, effectiveDay);
                },
              ),
            ),
          ),
        ),
        Expanded(
          flex: 2,
          child: Semantics(
            label: 'Day',
            child: KeyedSubtree(
              // Re-key when maxDay or effectiveDay changes so FormFieldState
              // never holds an out-of-range day after switching months.
              key: ValueKey(('day', maxDay, effectiveDay)),
              child: QuarkDropdownField<int>(
                key: const ValueKey('event_occasion_day'),
                initialValue: effectiveDay,
                items: [
                  for (var d = 1; d <= maxDay; d++)
                    DropdownMenuItem(value: d, child: Text('$d')),
                ],
                onChanged: (next) {
                  if (next != null) onChanged(month, next);
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}
