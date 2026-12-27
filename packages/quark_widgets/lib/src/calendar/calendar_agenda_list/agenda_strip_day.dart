import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import '../calendar_labels.dart';

/// One date in `AgendaWeekStrip`: its weekday initial, its number (on a
/// filled circle when it is today), and a dot under it when it has events.
///
/// Key prefixes: none of its own; the strip keys it
/// `calendar_strip_<dateKey>`.
class AgendaStripDay extends StatelessWidget {
  /// Creates the cell for [day].
  const AgendaStripDay({
    required this.day,
    required this.eventCount,
    required this.isToday,
    required this.onTap,
    super.key,
  });

  /// The date shown.
  final DateTime day;

  /// How many events fall on it; more than none draws the dot.
  final int eventCount;

  /// Whether it is today, drawn filled.
  final bool isToday;

  /// Called when the date is tapped.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      button: true,
      label: [
        CalendarLabels.dayTitle(day),
        if (isToday) 'today',
        if (eventCount > 0)
          '$eventCount ${eventCount == 1 ? 'event' : 'events'}',
      ].join(', '),
      excludeSemantics: true,
      // Excluding the child's semantics drops its tap too, so the node
      // carries its own (#2603).
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  CalendarLabels.weekdayNarrow(day.weekday),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: tokens.mutedForeground,
                  ),
                ),
              ),
              // At least its circle, a pill where large text outgrows it,
              // and scaled down where it outgrows the strip's column.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: isToday ? tokens.primary : null,
                    shape: const StadiumBorder(),
                  ),
                  child: Text(
                    '${day.day}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                      color: isToday
                          ? tokens.primaryForeground
                          : tokens.foreground,
                    ),
                  ),
                ),
              ),
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: eventCount > 0 ? tokens.secondaryForeground : null,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
