import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../calendar_labels.dart';

/// One weekday toggle chip in `RepeatCustomPanel`: shows the three-letter name
/// ("Tue") while announcing the full weekday ("Tuesday") to screen readers
/// (#4815).
///
/// Key prefixes: `event_repeat_weekday_<mon..sun>`.
class RepeatWeekdayChip extends StatelessWidget {
  /// Creates a toggle chip for [weekday] (`DateTime.monday`..`DateTime.sunday`).
  const RepeatWeekdayChip({
    required this.weekday,
    required this.selected,
    required this.onToggled,
    super.key,
  });

  /// The weekday (`DateTime.monday` through `DateTime.sunday`).
  final int weekday;

  /// Whether this weekday is currently included in the repeat schedule.
  final bool selected;

  /// Called when the chip is tapped.
  final VoidCallback onToggled;

  static const List<String> _keySuffix = [
    'mon',
    'tue',
    'wed',
    'thu',
    'fri',
    'sat',
    'sun',
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return FilterChip(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey('event_repeat_weekday_${_keySuffix[weekday - 1]}'),
      label: Semantics(
        label: CalendarLabels.weekday(weekday),
        excludeSemantics: true,
        child: Text(CalendarLabels.weekdayShort(weekday)),
      ),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onToggled(),
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: selected ? tokens.primary : tokens.secondaryForeground,
      ),
      backgroundColor: tokens.input,
      selectedColor: tokens.primary.withValues(alpha: 0.12),
      side: BorderSide(
        color: selected ? tokens.primary.withValues(alpha: 0.4) : tokens.border,
      ),
      shape: const StadiumBorder(),
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
  }
}
