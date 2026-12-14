import 'package:data_table/data_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The spreadsheet editor's More menu on a phone (#4229): Redo, Save, and
/// Export Excel workbook, the bar actions that do not fit beside Undo.
///
/// Redo follows [controller]'s history and Save is disabled while
/// [isSaving]. The sheet autosaves, so Save is only for saving now.
///
/// Key prefixes: `spreadsheet_editor_more` on the button, and
/// `spreadsheet_editor_redo`, `spreadsheet_editor_save` and
/// `spreadsheet_editor_export_xlsx` on its entries.
class SpreadsheetMoreMenu extends StatelessWidget {
  /// Creates the menu over the selected sheet's [controller].
  const SpreadsheetMoreMenu({
    required this.controller,
    required this.isSaving,
    required this.onSave,
    required this.onExportXlsx,
    super.key,
  });

  /// The sheet being shown, whose history Redo steps through.
  final DataSheetController controller;

  /// Whether a save is running.
  final bool isSaving;

  /// Saves the spreadsheet now.
  final VoidCallback onSave;

  /// Exports every sheet as one Excel workbook.
  final VoidCallback onExportXlsx;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => QuarkBarMenuButton(
        buttonKey: const ValueKey('spreadsheet_editor_more'),
        icon: QuarkIcons.more_vert,
        tooltip: 'More',
        menuChildren: [
          for (final (key, icon, label, onPressed) in [
            (
              'redo',
              QuarkIcons.redo,
              'Redo',
              controller.canRedo ? controller.redo : null,
            ),
            (
              'save',
              QuarkIcons.save,
              isSaving ? 'Saving…' : 'Save',
              isSaving ? null : onSave,
            ),
            (
              'export_xlsx',
              QuarkIcons.table_chart,
              'Export Excel workbook',
              onExportXlsx,
            ),
          ])
            MenuItemButton(
              key: ValueKey('spreadsheet_editor_$key'),
              onPressed: onPressed,
              child: quarkMenuLabel(leading: Icon(icon), label: Text(label)),
            ),
        ],
      ),
    );
  }
}
