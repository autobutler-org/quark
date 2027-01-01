import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/copy_download.dart' show otherFormatsLabel;
import 'package:quark/widgets/slides/chart/slide_chart_data_dialog.dart';
import 'package:quark/widgets/slides/slide_save_status.dart';
import 'package:quark/widgets/slides/slide_share_button.dart';
import 'package:quark/widgets/slides/toolbar/slide_phone_format_menu.dart';
import 'package:quark/widgets/slides/toolbar/slide_phone_insert_menu.dart';
import 'package:quark/widgets/slides/toolbar/slide_toolbar_actions.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The slide editor's More menu on a phone (#4230), the second of the bar's
/// two actions beside Present. It holds what the wide bar and toolbar show
/// and a phone has no room for: "Redo", the save state ("Saved", or "Retry
/// save" after a failure, which saves now), "Speaker notes", the "Insert"
/// and "Format" menus as submenus ([SlidePhoneInsertMenu],
/// [SlidePhoneFormatMenu]), "Share", "Version history" (#4714), which opens
/// the file's version history, "Download as …", which saves the
/// presentation in the remembered format as the wide bar's export button
/// does ([downloadLabel]), and "Other formats…" under it (#6095).
///
/// A view-only presentation has no Redo, save row or Insert, and Format
/// holds only what still works.
///
/// It listens to [controller], its tools and its text editing session, so
/// the submenus follow the selection.
///
/// Key prefixes: `slide_editor_more` on the button; `slide_more_redo`,
/// `slide_more_save`, `slide_more_notes`, `slide_more_share`,
/// `slide_more_versions`, `slide_more_export` and `slide_more_export_formats`
/// on its rows; the submenus'
/// own.
class SlideEditorMoreMenu extends StatelessWidget {
  /// The menu for [controller].
  const SlideEditorMoreMenu({
    required this.controller,
    required this.onImageFromDevice,
    required this.onImageFromQuark,
    required this.onOpenProperties,
    required this.onShowShortcuts,
    required this.onOpenTheme,
    required this.onOpenLayout,
    required this.onOpenTransition,
    required this.onFind,
    required this.onOpenTable,
    required this.onOpenChart,
    required this.onOpenNotes,
    this.onShare,
    this.onOpenVersions,
    this.downloadLabel = 'Download',
    this.onOtherFormats,
    super.key,
  });

  /// The open presentation.
  final SlideEditorController controller;

  /// Picks a picture on this device to insert.
  final VoidCallback onImageFromDevice;

  /// Picks a picture on the Quark to insert.
  final VoidCallback onImageFromQuark;

  /// Opens the properties sheet.
  final VoidCallback onOpenProperties;

  /// Opens the keyboard shortcuts dialog.
  final VoidCallback onShowShortcuts;

  /// Opens the theme picker sheet.
  final VoidCallback onOpenTheme;

  /// Opens the slide layout picker sheet.
  final VoidCallback onOpenLayout;

  /// Opens the transition picker sheet.
  final VoidCallback onOpenTransition;

  /// Opens the find bar.
  final VoidCallback onFind;

  /// Opens the table picker sheet.
  final VoidCallback onOpenTable;

  /// Opens the chart picker sheet.
  final VoidCallback onOpenChart;

  /// Opens the selected slide's speaker notes.
  final VoidCallback onOpenNotes;

  /// Opens the share sheet; null while there is nothing to share.
  final VoidCallback? onShare;

  /// Opens the version history; null leaves "Version history" out, as for a
  /// presentation on a USB drive, which keeps none.
  final VoidCallback? onOpenVersions;

  /// What the Download row says, such as "Download as PowerPoint".
  final String downloadLabel;

  /// Lists every format the presentation downloads as, to save in another;
  /// null leaves "Other formats…" out.
  final VoidCallback? onOtherFormats;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      controller,
      controller.tools,
      controller.textEditing,
      AppSettings.instance.apps,
    ]),
    builder: (context, _) {
      final c = controller;
      final actions = SlideToolbarActions(
        c,
        onImageFromDevice: onImageFromDevice,
        onImageFromQuark: onImageFromQuark,
        onEditChartData: () => SlideChartDataDialog.edit(context, c),
      );
      final (saveIcon, saveLabel, _) = SlideSaveStatus.describe(c.saveState);
      final hasPresentation = c.presentation != null;
      MenuItemButton row(
        String key,
        IconData icon,
        String label,
        VoidCallback? onPressed,
      ) => MenuItemButton(
        key: ValueKey(key),
        onPressed: onPressed,
        child: quarkMenuLabel(leading: Icon(icon), label: Text(label)),
      );
      return QuarkBarMenuButton(
        buttonKey: const ValueKey('slide_editor_more'),
        icon: QuarkIcons.more_vert,
        tooltip: 'More',
        isBusy: c.isExporting,
        menuChildren: [
          if (!c.isReadOnly) ...[
            row(
              'slide_more_redo',
              QuarkIcons.redo,
              'Redo',
              c.canRedo ? c.redo : null,
            ),
            // Always enabled, as a save with nothing to save does nothing:
            // a menu row turning on or off closes its menu's open
            // submenus, and the autosave finishes while one is open.
            row('slide_more_save', saveIcon, saveLabel, c.save),
          ],
          if (c.selectedSlideId != null)
            row(
              'slide_more_notes',
              QuarkIcons.notes_rounded,
              'Speaker notes',
              onOpenNotes,
            ),
          if (!c.isReadOnly)
            SlidePhoneInsertMenu(
              actions: actions,
              onOpenTable: onOpenTable,
              onOpenChart: onOpenChart,
              asSubmenu: true,
            ),
          SlidePhoneFormatMenu(
            actions: actions,
            onOpenProperties: onOpenProperties,
            onShowShortcuts: onShowShortcuts,
            onOpenTheme: onOpenTheme,
            onOpenLayout: onOpenLayout,
            onOpenTransition: onOpenTransition,
            onFind: onFind,
            readOnly: c.isReadOnly,
            asSubmenu: true,
          ),
          row(
            'slide_more_share',
            QuarkIcons.share_outlined,
            SlideShareButton.label,
            onShare,
          ),
          if (onOpenVersions != null)
            row(
              'slide_more_versions',
              QuarkIcons.history,
              VersionHistoryButton.label,
              hasPresentation ? onOpenVersions : null,
            ),
          row(
            'slide_more_export',
            QuarkIcons.download_outlined,
            downloadLabel,
            hasPresentation && !c.isExporting ? c.download : null,
          ),
          if (onOtherFormats case final onOtherFormats?)
            row(
              'slide_more_export_formats',
              QuarkIcons.more_horiz_rounded,
              otherFormatsLabel,
              hasPresentation && !c.isExporting ? onOtherFormats : null,
            ),
        ],
      );
    },
  );
}
