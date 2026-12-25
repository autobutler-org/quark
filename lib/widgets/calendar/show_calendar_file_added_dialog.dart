import 'package:material_ui/material_ui.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/calendar/calendar_file_added_dialog.dart';

/// Opens [CalendarFileAddedDialog] over Files once the calendar file called
/// [fileName] was imported with [result] (#5451). It answers whether the
/// person asked to open the calendar; closing the dialog any other way is
/// no.
Future<bool> showCalendarFileAddedDialog(
  BuildContext context, {
  required String fileName,
  required ICalImportResult result,
}) async =>
    await QuarkWidget.showDialog<bool>(
      context,
      useRootNavigator: true,
      builder: (_) =>
          CalendarFileAddedDialog(fileName: fileName, result: result),
    ) ??
    false;
