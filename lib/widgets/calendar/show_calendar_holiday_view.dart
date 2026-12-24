import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens a read-only public holiday to view (#4887): the package's
/// [CalendarHolidayView] in a bottom sheet on a phone and a dialog on a wider
/// screen. Returns true when **Add an event on this day** was pressed so the
/// caller can open the new-event form pre-filled for that date.
Future<bool> showCalendarHolidayView(
  BuildContext context, {
  required CalendarHolidayItem holiday,
}) async {
  Widget view(BuildContext ctx) => CalendarHolidayView(
    holiday: holiday,
    onAddEvent: () => Navigator.of(ctx).pop(true),
    onClose: () => Navigator.of(ctx).pop(false),
  );
  final compact =
      MediaQuery.sizeOf(context).width < QuarkBarChip.compactBreakpoint;
  final addEvent = compact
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
  return addEvent ?? false;
}
