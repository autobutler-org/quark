import 'package:material_ui/material_ui.dart';

import '../layout/quark_app_bar.dart';
import 'quark_reader_panel.dart';
import 'quark_reader_settings_sheet/reader_settings_panel.dart';

/// A book reader's "Text and page" panel beside the page it changes: a
/// [QuarkReaderPanel], a bottom sheet on a phone and a side panel on a wide
/// screen, both drawn in the page's layout rather than over it, so the page
/// re-lays out live as a setting moves.
///
/// Below [QuarkAppBar.compactBreakpoint] wide the panel sits under [page]
/// and takes at most [maxHeightFactor] of the height, so the top half of
/// the page always shows. From there up it is a [sideWidth] column at the
/// end of the row. While [isOpen] is false only [page] is drawn. The panel
/// appears and goes without motion, so it needs nothing for reduced motion.
///
/// The panel holds [sections] in order, the controls each reading setting
/// brings (`QuarkReaderTextSizeControl`, `QuarkReaderBoldnessControl`), so
/// a new setting adds a section without touching this layout. Under them are
/// an optional Show reading tips button (when [onShowTips] is supplied) and a
/// Reset to defaults button; the caller asks before resetting.
///
/// Key prefixes: `reader_settings_panel` on the panel,
/// `reader_settings_close` on its close button, `reader_show_tips` on Show
/// reading tips, and `reader_reset` on Reset to defaults.
///
/// ```dart
/// QuarkReaderSettingsSheet(
///   isOpen: controller.settingsOpen,
///   page: QuarkBookView(...),
///   sections: [
///     QuarkReaderTextSizeControl(...),
///     QuarkReaderBoldnessControl(...),
///   ],
///   onReset: confirmReset,
///   onClose: controller.closeSettings,
/// );
/// ```
class QuarkReaderSettingsSheet extends StatelessWidget {
  /// Creates the panel beside [page].
  const QuarkReaderSettingsSheet({
    required this.isOpen,
    required this.page,
    required this.sections,
    required this.onReset,
    required this.onClose,
    this.onShowTips,
    this.title = 'Text and page',
    super.key,
  });

  /// The most of the height the panel takes on a phone.
  static const double maxHeightFactor = 0.5;

  /// The panel's width on a wide screen.
  static const double sideWidth = QuarkReaderPanel.sideWidth;

  /// Whether the panel shows.
  final bool isOpen;

  /// The page the settings change; it fills whatever the panel leaves.
  final Widget page;

  /// The panel's controls, top to bottom.
  final List<Widget> sections;

  /// Called when Reset to defaults is tapped.
  final VoidCallback onReset;

  /// Called when Show reading tips is tapped; null omits the button.
  final VoidCallback? onShowTips;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// The panel's heading.
  final String title;

  @override
  Widget build(BuildContext context) => QuarkReaderPanel(
    isOpen: isOpen,
    page: page,
    title: title,
    onClose: onClose,
    keyPrefix: 'reader_settings',
    maxHeightFactor: maxHeightFactor,
    child: ReaderSettingsPanel(
      sections: sections,
      onReset: onReset,
      onShowTips: onShowTips,
    ),
  );
}
