import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/calendar_print_layout.dart';
import '../theme/quark_tokens.dart';

/// Asks how to print the calendar on show (#4867): as a month grid or as a
/// list by day, and whether in large print.
///
/// The choice lives in the caller: it passes [layout] and [largePrint] and
/// gets each change back through [onLayoutChanged] and [onLargePrintChanged].
/// Month is offered only while [canPrintMonth], which the caller sets when
/// the whole month is on show; otherwise the list is the only layout and the
/// choice is not shown. [subject] names what prints, "February 2026" or
/// "Sam's calendar, Feb 9 – 15, 2026".
///
/// It does not close itself or print: [onPrint] fires, and the caller builds
/// the page and opens the platform's print dialog. [isPrinting] disables
/// both buttons while it does, and a failure comes back in as [error].
///
/// Key prefixes: `calendar_print_layout_month`, `calendar_print_layout_list`,
/// `calendar_print_large`, `calendar_print_cancel` and `calendar_print_go`.
///
/// ```dart
/// CalendarPrintDialog(
///   subject: 'February 2026',
///   canPrintMonth: true,
///   layout: layout,
///   largePrint: large,
///   onLayoutChanged: (value) => setState(() => layout = value),
///   onLargePrintChanged: (value) => setState(() => large = value),
///   onPrint: print,
///   onCancel: () => Navigator.of(context).pop(),
/// )
/// ```
class CalendarPrintDialog extends StatelessWidget {
  /// Creates the dialog for printing [subject].
  const CalendarPrintDialog({
    required this.subject,
    required this.layout,
    required this.largePrint,
    required this.onLayoutChanged,
    required this.onLargePrintChanged,
    required this.onPrint,
    required this.onCancel,
    this.canPrintMonth = true,
    this.isPrinting = false,
    this.error,
    super.key,
  });

  /// What prints, in words.
  final String subject;

  /// The layout chosen. Read as [CalendarPrintLayout.list] while
  /// [canPrintMonth] is false.
  final CalendarPrintLayout layout;

  /// Whether the type is raised for reading at a distance.
  final bool largePrint;

  /// Whether the month grid is offered.
  final bool canPrintMonth;

  /// Called with the layout picked.
  final ValueChanged<CalendarPrintLayout> onLayoutChanged;

  /// Called when the Large print switch is flipped.
  final ValueChanged<bool> onLargePrintChanged;

  /// Called when **Print** is tapped.
  final VoidCallback onPrint;

  /// Called when **Cancel** is tapped.
  final VoidCallback onCancel;

  /// Whether the page is being built and sent to the print dialog.
  final bool isPrinting;

  /// A sentence saying why printing failed, composed by the caller.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final chosen = canPrintMonth ? layout : CalendarPrintLayout.list;
    return AlertDialog(
      scrollable: true,
      title: const Text('Print'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(subject),
            if (canPrintMonth) ...[
              SizedBox(height: tokens.spacingSm),
              RadioGroup<CalendarPrintLayout>(
                groupValue: chosen,
                onChanged: (value) {
                  if (value != null && !isPrinting) onLayoutChanged(value);
                },
                child: const Column(
                  children: [
                    RadioListTile<CalendarPrintLayout>(
                      key: ValueKey('calendar_print_layout_month'),
                      contentPadding: EdgeInsets.zero,
                      value: CalendarPrintLayout.month,
                      title: Text('Month'),
                      subtitle: Text('A grid with a box for each day'),
                    ),
                    RadioListTile<CalendarPrintLayout>(
                      key: ValueKey('calendar_print_layout_list'),
                      contentPadding: EdgeInsets.zero,
                      value: CalendarPrintLayout.list,
                      title: Text('List'),
                      subtitle: Text('Each day with times, titles and places'),
                    ),
                  ],
                ),
              ),
            ],
            SwitchListTile(
              key: const ValueKey('calendar_print_large'),
              contentPadding: EdgeInsets.zero,
              value: largePrint,
              onChanged: isPrinting ? null : onLargePrintChanged,
              title: const Text('Large print'),
            ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(error, style: TextStyle(color: tokens.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('calendar_print_cancel'),
          onPressed: isPrinting ? null : onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('calendar_print_go'),
          onPressed: isPrinting ? null : onPrint,
          child: isPrinting ? const QuarkLoader(size: 20) : const Text('Print'),
        ),
      ],
    );
  }
}
