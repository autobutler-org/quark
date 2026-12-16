import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/widgets/calendar/calendar_print_dialog_host.dart';

/// Opens [CalendarPrintDialogHost] over the calendar (#4867): prints what
/// [calendar] has on show as a month grid or a list. It completes when the
/// dialog closes.
Future<void> showCalendarPrintDialog(
  BuildContext context, {
  required CalendarController calendar,
}) => showDialog<void>(
  context: context,
  builder: (_) => CalendarPrintDialogHost(calendar: calendar),
);
