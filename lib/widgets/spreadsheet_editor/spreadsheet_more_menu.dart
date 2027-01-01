import 'package:data_table/data_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/copy_download.dart' show otherFormatsLabel;
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The spreadsheet editor's More menu on a phone (#4229): Redo, Save, Share,
/// Download and **Other formats…**, the bar actions that do not fit beside
/// Undo. Download names the format it saves in, [downloadLabel] (#6095).
///
/// Redo follows [controller]'s history and Save is disabled while
/// [isSaving]. The sheet autosaves, so Save is only for saving now.
///
/// Key prefixes: `spreadsheet_editor_more` on the button, and
/// `spreadsheet_editor_redo`, `spreadsheet_editor_save`,
/// `spreadsheet_editor_share`, `spreadsheet_editor_download` and
/// `spreadsheet_editor_download_formats` on its entries.
class SpreadsheetMoreMenu extends StatelessWidget {
  /// Creates the menu over the selected sheet's [controller].
  const SpreadsheetMoreMenu({
    required this.controller,
    required this.isSaving,
    required this.onSave,
    required this.onShare,
    required this.onDownload,
    required this.downloadLabel,
    required this.onOtherFormats,
    super.key,
  });

  /// The sheet being shown, whose history Redo steps through.
  final DataSheetController controller;

  /// Whether a save is running.
  final bool isSaving;

  /// Saves the spreadsheet now.
  final VoidCallback onSave;

  /// Opens the share sheet.
  final VoidCallback onShare;

  /// Downloads every sheet as one file other apps open.
  final VoidCallback onDownload;

  /// What the Download entry says, such as "Download as Excel".
  final String downloadLabel;

  /// Lists every format the spreadsheet downloads as, to save in another.
  final VoidCallback onOtherFormats;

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
            ('share', QuarkIcons.share_outlined, 'Share…', onShare),
            (
              'download',
              QuarkIcons.download_outlined,
              downloadLabel,
              onDownload,
            ),
            (
              'download_formats',
              QuarkIcons.more_horiz_rounded,
              otherFormatsLabel,
              onOtherFormats,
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
