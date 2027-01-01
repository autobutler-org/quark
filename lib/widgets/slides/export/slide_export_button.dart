import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/copy_download.dart' show otherFormatsLabel;
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The slide editor's bar action that saves the presentation to this device,
/// as PowerPoint unless another format was picked (#1172, #5875): a download
/// glyph explained by its tooltip, [label], which names the format it saves
/// in and is also what a screen reader announces it as. While [isExporting]
/// it shows a spinner and refuses taps, so a download runs once however often
/// it is tapped.
///
/// With [onOtherFormats] the button opens a menu of two rows (#6095): [label],
/// which calls [onPressed], and "Other formats…", which calls
/// [onOtherFormats]. Without it a tap downloads straight away.
///
/// Key prefixes: `slide_editor_export_pptx` on the button, and
/// `slide_editor_export_default` and `slide_editor_export_formats` on its
/// menu's rows.
///
/// ```dart
/// SlideExportButton(
///   isExporting: controller.isExporting,
///   label: 'Download as PowerPoint',
///   onPressed: controller.download,
///   onOtherFormats: downloadInOtherFormat,
/// );
/// ```
class SlideExportButton extends StatelessWidget {
  /// Creates the button; a null [onPressed] shows it disabled.
  const SlideExportButton({
    required this.isExporting,
    required this.onPressed,
    this.label = 'Download',
    this.onOtherFormats,
    super.key = const ValueKey('slide_editor_export_pptx'),
  });

  /// What the tooltip and a screen reader call the action, such as
  /// "Download as PowerPoint".
  final String label;

  /// Whether an export is running.
  final bool isExporting;

  /// Starts the export; null while there is no presentation to export.
  final VoidCallback? onPressed;

  /// Lists every format the presentation downloads as; null leaves the menu
  /// out.
  final VoidCallback? onOtherFormats;

  @override
  Widget build(BuildContext context) {
    final onPressed = this.onPressed;
    final onOtherFormats = this.onOtherFormats;
    if (onOtherFormats == null) {
      return QuarkBarIconButton(
        icon: QuarkIcons.download_outlined,
        tooltip: label,
        isBusy: isExporting,
        onPressed: onPressed,
      );
    }
    return QuarkBarMenuButton(
      icon: QuarkIcons.download_outlined,
      tooltip: label,
      isBusy: isExporting,
      enabled: onPressed != null && !isExporting,
      menuChildren: [
        for (final (key, icon, text, action) in [
          (
            'slide_editor_export_default',
            QuarkIcons.download_outlined,
            label,
            onPressed,
          ),
          (
            'slide_editor_export_formats',
            QuarkIcons.more_horiz_rounded,
            otherFormatsLabel,
            onOtherFormats,
          ),
        ])
          MenuItemButton(
            key: ValueKey(key),
            onPressed: action,
            child: quarkMenuLabel(leading: Icon(icon), label: Text(text)),
          ),
      ],
    );
  }
}
