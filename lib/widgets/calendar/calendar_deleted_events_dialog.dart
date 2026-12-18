import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/deleted_calendar_events_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Hosts [CalendarDeletedEventsList] over [DeletedCalendarEventsController]
/// (#4828): renders the title bar, maps load errors with [Errors], and
/// restores events on demand.
class CalendarDeletedEventsDialog extends StatelessWidget {
  /// Creates the Recently deleted view wired to [controller].
  const CalendarDeletedEventsDialog({
    required this.controller,
    required this.now,
    super.key,
  });

  /// Loads and restores soft-deleted calendar events.
  final DeletedCalendarEventsController controller;

  /// The current time relative delete labels are measured from.
  final DateTime now;

  Future<void> _restore(BuildContext context, int id) async {
    try {
      await controller.restore(id);
      if (context.mounted) {
        showMessage(context, 'Event restored');
      }
    } catch (e) {
      if (context.mounted) {
        showMessage(context, Errors.message(e, 'restore the event'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final titleStyle = Theme.of(context).textTheme.titleMedium;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacingMd,
            tokens.spacingMd,
            tokens.spacingSm,
            tokens.spacingSm,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Recently deleted',
                  style: titleStyle?.copyWith(color: tokens.foreground),
                ),
              ),
              TextButton(
                key: const ValueKey('calendar_deleted_close'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: tokens.border),
        Expanded(
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final error = controller.error;
              return CalendarDeletedEventsList(
                events: [for (final item in controller.items) item.toItem()],
                now: now,
                isLoading: controller.isLoading,
                error: error == null
                    ? null
                    : Errors.message(error, 'load recently deleted events'),
                onRetry: controller.load,
                restoringIds: controller.restoringIds,
                onRestore: (id) => _restore(context, id),
              );
            },
          ),
        ),
      ],
    );
  }
}
