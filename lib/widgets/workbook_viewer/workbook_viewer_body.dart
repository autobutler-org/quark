import 'package:data_table/data_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/workbook_viewer_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The workbook viewer's surface: the disconnected state when the Quark cannot
/// be reached, otherwise a [QuarkWorkbookView] fed from [controller], drawing
/// the active sheet in a read-only [DataSheet].
class WorkbookViewerBody extends StatelessWidget {
  /// Creates the body wired to [controller].
  const WorkbookViewerBody({required this.controller, super.key});

  /// The viewer's state; the caller rebuilds this widget when it changes.
  final WorkbookViewerController controller;

  @override
  Widget build(BuildContext context) {
    final error = controller.error;
    if (error != null && isQuarkUnreachableError(error)) {
      return QuarkDisconnectedView(
        hostAddress: AppSettings.instance.activeHost,
        onRetry: controller.load,
      );
    }
    final clipboard = isClipboardAvailable
        ? const DataSheetClipboard(
            read: readClipboardText,
            write: writeClipboardText,
          )
        : DataSheetClipboard.memory;
    final phone = QuarkAppBar.isCompact(context);
    return QuarkWorkbookView(
      tabNames: controller.tabNames,
      selectedIndex: controller.selectedIndex,
      onSelectTab: controller.selectTab,
      isLoading: controller.isLoading,
      error: error == null
          ? null
          : Errors.message(error, 'open the spreadsheet'),
      onRetry: controller.load,
      sheetBuilder: (context, index) {
        final tab = controller.tabs[index];
        return DataSheet(
          key: ObjectKey(tab),
          controller: tab.controller,
          table: tab.table,
          readOnly: true,
          showFormulaBar: true,
          clipboard: clipboard,
          phoneLayout: phone,
        );
      },
    );
  }
}
