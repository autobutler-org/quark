import 'package:material_ui/material_ui.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/calendar/calendar_import_summary.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What adding a calendar file from Files did (#5451): the file's name, then
/// the same summary the Sync dialog shows after an import
/// ([CalendarImportSummary]), with a way on to the calendar.
///
/// It pops `true` when the person asks to open the calendar and `false` on
/// Done.
///
/// Keys: `calendar_file_added_open` on Open calendar and
/// `calendar_file_added_done` on Done.
class CalendarFileAddedDialog extends StatelessWidget {
  /// Shows what importing the file called [fileName] did, [result].
  const CalendarFileAddedDialog({
    required this.fileName,
    required this.result,
    super.key,
  });

  /// The calendar file's name, as Files lists it.
  final String fileName;

  /// The import's answer.
  final ICalImportResult result;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return QuarkWidget.alertDialog(
      scrollable: true,
      title: const Text('Added to calendar'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(fileName, style: Theme.of(context).textTheme.titleSmall),
          SizedBox(height: tokens.spacingSm),
          CalendarImportSummary(result: result),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('calendar_file_added_open'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Open calendar'),
        ),
        TextButton(
          key: const ValueKey('calendar_file_added_done'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
