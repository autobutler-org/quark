import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/calendar_deleted_event_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_deleted_events_list/calendar_deleted_event_row.dart';

/// The list of recently deleted calendar events kept for 30 days (#4828): a
/// retention notice at the top, explicit loading, error and empty states, and
/// one row per deleted event with a **Restore** button and no permanent delete
/// button.
///
/// Key prefixes: `calendar_deleted_retention_notice`,
/// `calendar_deleted_loading`, `calendar_deleted_error`,
/// `calendar_deleted_retry`, `calendar_deleted_empty`,
/// `calendar_deleted_row_<id>` and `calendar_deleted_restore_<id>`.
///
/// ```dart
/// CalendarDeletedEventsList(
///   events: deletedEvents,
///   now: DateTime.now(),
///   onRestore: restoreEvent,
/// );
/// ```
class CalendarDeletedEventsList extends StatelessWidget {
  /// Creates the recently deleted calendar events list.
  const CalendarDeletedEventsList({
    required this.events,
    required this.now,
    required this.onRestore,
    this.isLoading = false,
    this.error,
    this.onRetry,
    this.restoringIds = const {},
    super.key,
  });

  /// Soft-deleted events to show, newest deleted first.
  final List<CalendarDeletedEventItem> events;

  /// The current time relative delete timestamps are measured from.
  final DateTime now;

  /// Restores the event with the given id, or null to disable restoring.
  final ValueChanged<int>? onRestore;

  /// Whether the list is loading. The loader replaces the list only while
  /// [events] is empty.
  final bool isLoading;

  /// Why loading failed, worded by the caller, or null.
  final String? error;

  /// Retries loading when [error] is shown, or null to hide the retry button.
  final VoidCallback? onRetry;

  /// Event ids currently being restored.
  final Set<int> restoringIds;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final error = this.error;
    final restore = onRestore;

    final notice = Text(
      'Deleted events are kept for 30 days.',
      key: const ValueKey('calendar_deleted_retention_notice'),
      style: textTheme.bodySmall?.copyWith(color: tokens.mutedForeground),
    );

    if (events.isEmpty) {
      return ListView(
        padding: EdgeInsets.all(tokens.spacingMd),
        children: [
          notice,
          SizedBox(height: tokens.spacingLg),
          if (isLoading)
            const Center(
              key: ValueKey('calendar_deleted_loading'),
              child: QuarkLoader(size: 24),
            )
          else if (error != null)
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  error,
                  key: const ValueKey('calendar_deleted_error'),
                  style: textTheme.bodyMedium?.copyWith(color: tokens.error),
                ),
                if (onRetry != null) ...[
                  SizedBox(height: tokens.spacingSm),
                  OutlinedButton(
                    key: const ValueKey('calendar_deleted_retry'),
                    onPressed: onRetry,
                    child: const Text('Try again'),
                  ),
                ],
              ],
            )
          else
            Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingMd),
              child: Text(
                'Nothing deleted in the last 30 days.',
                key: const ValueKey('calendar_deleted_empty'),
                style: textTheme.bodyMedium?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
            ),
        ],
      );
    }

    return ListView.separated(
      padding: EdgeInsets.all(tokens.spacingMd),
      itemCount: events.length + 1 + (error != null ? 1 : 0),
      separatorBuilder: (_, _) => SizedBox(height: tokens.spacingSm),
      itemBuilder: (context, index) {
        if (index == 0) return notice;
        var offset = 1;
        if (error != null) {
          if (index == 1) {
            return Text(
              error,
              key: const ValueKey('calendar_deleted_error'),
              style: textTheme.bodyMedium?.copyWith(color: tokens.error),
            );
          }
          offset = 2;
        }
        final event = events[index - offset];
        return CalendarDeletedEventRow(
          event: event,
          now: now,
          isRestoring: restoringIds.contains(event.id),
          onRestore: restore == null ? null : () => restore(event.id),
        );
      },
    );
  }
}
