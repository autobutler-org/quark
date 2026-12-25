import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Warning card shown inside `CalendarSyncDialog` when the bulk-wipe circuit
/// breaker detects that many synced events disappeared from this phone's
/// `Quark` calendar in a single pass (#4890, #5485).
///
/// Pauses deletion so household events are never wiped by accident, offering
/// **Restore to phone** (`phone_calendar_bulk_restore`) and
/// **Delete from Quark** (`phone_calendar_bulk_delete`).
class PhoneCalendarBulkRemovalCard extends StatelessWidget {
  /// Creates the warning card for [removedCount] paused deletions.
  const PhoneCalendarBulkRemovalCard({
    required this.removedCount,
    required this.onRestoreToPhone,
    required this.onDeleteFromQuark,
    this.isBusy = false,
    super.key,
  });

  /// How many synced events disappeared from the phone's `Quark` calendar.
  final int removedCount;

  /// Whether a resolution or sync pass is currently running.
  final bool isBusy;

  /// Puts the removed events back on this phone's `Quark` calendar.
  final VoidCallback onRestoreToPhone;

  /// Soft-deletes the removed events from Quark (into 30-day Recently deleted).
  final VoidCallback onDeleteFromQuark;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final headline = removedCount == 1
        ? "1 event was removed from this phone's calendar"
        : "$removedCount events were removed from this phone's calendar";

    return Container(
      key: const ValueKey('phone_calendar_bulk_warning'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.error),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingSm,
        children: [
          Text(
            headline,
            style: theme.textTheme.titleSmall?.copyWith(
              color: tokens.error,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Text(
            'Sync paused so nothing was deleted from your Quark by mistake. '
            'Choose whether to put them back on this phone or delete them from '
            'your Quark.',
            style: theme.textTheme.bodySmall,
          ),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            children: [
              OutlinedButton(
                key: const ValueKey('phone_calendar_bulk_restore'),
                onPressed: isBusy ? null : onRestoreToPhone,
                child: const Text('Restore to phone'),
              ),
              FilledButton(
                key: const ValueKey('phone_calendar_bulk_delete'),
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.error,
                  foregroundColor: tokens.errorForeground,
                ),
                onPressed: isBusy ? null : onDeleteFromQuark,
                child: const Text('Delete from Quark'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
