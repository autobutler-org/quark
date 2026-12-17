import 'package:material_ui/material_ui.dart';

/// What the reader chose when the `.qsheet` a conversion would write is
/// already there.
enum WorkbookConvertConflictChoice {
  /// Open the `.qsheet` that is already there and convert nothing.
  openExisting,

  /// Convert again over it.
  replace,
}

/// Asks what to do when "Open as Quark sheet" finds its `.qsheet` already
/// there (#3272). Converting again would throw away whatever was done to it,
/// so the reader chooses; the dialog pops with a
/// [WorkbookConvertConflictChoice], or null for Cancel.
///
/// Keys: `workbook_convert_cancel`, `workbook_convert_replace`, and
/// `workbook_convert_open_existing`.
class WorkbookConvertConflictDialog extends StatelessWidget {
  /// The name of the `.qsheet` that is already there.
  final String qsheetName;

  /// The name of the workbook being converted.
  final String sourceName;

  /// Creates the conflict dialog for [qsheetName] and [sourceName].
  const WorkbookConvertConflictDialog({
    required this.qsheetName,
    required this.sourceName,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Spreadsheet already exists'),
      content: Text(
        '"$qsheetName" is already here. Open it, or replace it with a fresh '
        'copy of "$sourceName"?',
      ),
      actions: [
        TextButton(
          key: const ValueKey('workbook_convert_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const ValueKey('workbook_convert_replace'),
          onPressed: () =>
              Navigator.of(context).pop(WorkbookConvertConflictChoice.replace),
          child: const Text('Replace'),
        ),
        FilledButton(
          key: const ValueKey('workbook_convert_open_existing'),
          onPressed: () => Navigator.of(
            context,
          ).pop(WorkbookConvertConflictChoice.openExisting),
          child: const Text('Open existing'),
        ),
      ],
    );
  }
}
