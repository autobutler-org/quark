import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens an event of a followed calendar to read (#4885): the package's
/// [CalendarFollowedEventView] in a bottom sheet on a phone and a dialog on a
/// wider screen, like the event form. It completes with true when Copy to
/// my calendar was pressed, for the caller to open the form on a copy.
///
/// It stands in for the event read view (#4823) until that lands.
Future<bool> showCalendarFollowedEvent(
  BuildContext context, {
  required CalendarEventItem item,
  required String calendarName,
  String notes = '',
}) async {
  Widget view(BuildContext ctx) => CalendarFollowedEventView(
    event: item,
    calendarName: calendarName,
    notes: notes,
    onCopy: () => Navigator.of(ctx).pop(true),
    onClose: () => Navigator.of(ctx).pop(false),
  );
  final compact =
      MediaQuery.sizeOf(context).width < QuarkBarChip.compactBreakpoint;
  final copy = compact
      ? await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          builder: view,
        )
      : await showDialog<bool>(
          context: context,
          builder: (ctx) => Dialog(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: view(ctx),
            ),
          ),
        );
  return copy ?? false;
}
