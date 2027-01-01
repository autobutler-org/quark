import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart';
import 'package:material_ui/material_ui.dart' hide DataTable, DataRow, DataCell;
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/copy_download.dart' show otherFormatsLabel;
import 'package:quark/widgets/spreadsheet_editor/sheet_format_palette.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One tab of a spreadsheet: the control bar and the formatting toolbar
/// above the grid they drive. The formatting colors come from the theme's
/// [QuarkTokens].
///
/// On a phone (narrower than [QuarkAppBar.compactBreakpoint]) the grid is
/// laid out for touch, with a 48 px formula bar on top that is where cells
/// are edited, and the two toolbars become one row under the grid, shown
/// only while a cell is selected (#4229).
///
/// Both share the system clipboard, so cells copy to and paste from Google
/// Sheets and Excel. Where the browser blocks the clipboard (plain HTTP) they
/// fall back to an in-app one.
///
/// [onDownload] puts the control bar's Download button up; downloading
/// the whole spreadsheet, every tab of it, is the page's to do.
class SheetTabView extends StatelessWidget {
  final DataSheetController controller;
  final DataTable table;

  /// Called when the control bar's "Download" is tapped. Null
  /// hides the button.
  final VoidCallback? onDownload;

  /// What the Download button is called, such as "Download as Excel".
  final String downloadLabel;

  /// Lists every format the spreadsheet downloads as (#6095). Null leaves
  /// Download a plain button.
  final VoidCallback? onOtherFormats;

  const SheetTabView({
    required this.controller,
    required this.table,
    this.onDownload,
    this.downloadLabel = 'Download',
    this.onOtherFormats,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final clipboard = isClipboardAvailable
        ? const DataSheetClipboard(
            read: readClipboardText,
            write: writeClipboardText,
          )
        : DataSheetClipboard.memory;
    final tokens = QuarkTokens.of(context);
    final phone = QuarkAppBar.isCompact(context);
    final bars = [
      DataSheetControlBar(
        controller: controller,
        clipboard: clipboard,
        onDownload: onDownload,
        downloadLabel: downloadLabel,
        onDownloadOtherFormats: onOtherFormats,
        otherFormatsLabel: otherFormatsLabel,
      ),
      DataSheetFormatBar(
        controller: controller,
        textColors: sheetTextSwatches(tokens),
        fillColors: sheetFillSwatches(tokens),
      ),
    ];
    final grid = Expanded(
      child: DataSheet(
        controller: controller,
        table: table,
        clipboard: clipboard,
        phoneLayout: phone,
      ),
    );
    // Each toolbar scrolls sideways; the scroller adds the wheel mapping and
    // edge chevrons every other toolbar has (#2770). Its unbounded width also
    // keeps the formatting toolbar a row on a phone rather than folding it
    // into a menu.
    if (!phone) {
      return Column(
        children: [
          for (final bar in bars)
            Align(
              alignment: Alignment.centerLeft,
              child: QuarkToolbarScroller(child: bar),
            ),
          grid,
        ],
      );
    }
    return Column(
      children: [
        grid,
        ListenableBuilder(
          listenable: controller,
          builder: (context, _) => controller.selection.contextRow < 0
              ? const SizedBox.shrink()
              : QuarkToolbarScroller(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: bars.reversed.toList(),
                  ),
                ),
        ),
      ],
    );
  }
}
