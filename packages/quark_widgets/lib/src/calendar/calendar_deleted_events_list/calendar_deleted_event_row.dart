import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../models/calendar_deleted_event_item.dart';
import '../../models/calendar_repeat.dart';
import '../../theme/quark_tokens.dart';
import '../calendar_labels.dart';

/// One soft-deleted calendar event row inside `CalendarDeletedEventsList`
/// (#4828): the event's title, when it was, who deleted it and when, and a
/// Restore button (with no permanent delete button).
class CalendarDeletedEventRow extends StatelessWidget {
  /// Creates a row for [event].
  const CalendarDeletedEventRow({
    required this.event,
    required this.now,
    required this.onRestore,
    this.isRestoring = false,
    super.key,
  });

  /// The deleted event to show.
  final CalendarDeletedEventItem event;

  /// The current time relative delete labels are measured from.
  final DateTime now;

  /// Restores [event], or null when restoring is not offered.
  final VoidCallback? onRestore;

  /// Whether a restore request for [event] is currently in flight.
  final bool isRestoring;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final whenBase = CalendarLabels.eventSpan(
      event.start,
      event.end,
      allDay: event.allDay,
      use24Hour: use24Hour,
    );
    final when = event.repeat == CalendarRepeat.none
        ? whenBase
        : '$whenBase · ${CalendarLabels.repeatShort(event.repeat)}';
    final deletedMeta = CalendarLabels.deletedByWhen(
      event.deletedBy,
      event.deletedAt,
      now,
    );

    return DecoratedBox(
      key: ValueKey('calendar_deleted_row_${event.id}'),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    event.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall?.copyWith(
                      color: tokens.cardForeground,
                    ),
                  ),
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    when,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: tokens.secondaryForeground,
                    ),
                  ),
                  SizedBox(height: tokens.spacingXs),
                  Text(
                    deletedMeta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: tokens.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: tokens.spacingSm),
            OutlinedButton(
              key: ValueKey('calendar_deleted_restore_${event.id}'),
              onPressed: isRestoring ? null : onRestore,
              child: isRestoring
                  ? const QuarkLoader(size: 20)
                  : const Text('Restore'),
            ),
          ],
        ),
      ),
    );
  }
}
