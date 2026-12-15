import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/slides/chart/slide_chart_data_dialog.dart';
import 'package:quark/widgets/slides/toolbar/slide_format_row.dart';
import 'package:quark/widgets/slides/toolbar/slide_tool_row.dart';
import 'package:quark/widgets/slides/toolbar/slide_toolbar_actions.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The slide editor's toolbar under the app bar (#1167).
///
/// At [QuarkAppBarBottom.collapseBreakpoint] and wider it is two rows: the
/// [SlideToolRow] of drawing tools and the picture menu, and the
/// [SlideFormatRow] of formatting for whatever is selected. Narrower — the
/// same breakpoint every page's second bar row folds at — it takes no room:
/// a phone's slide needs the height, so the rows fold into the labeled
/// "Insert" and "Format" menus of the `SlidePhoneToolbar` in the bar's
/// second row, never an anonymous overflow.
///
/// A view-only presentation ([SlideEditorController.isReadOnly]) keeps only
/// the find and shortcuts buttons and the pane toggles: the tools and the
/// formatting row are gone.
///
/// It listens to [controller], its tools and its text editing session, so
/// the toggles follow the selection and the caret. The chart group's
/// "Edit data" opens the `SlideChartDataDialog`. Every control acts
/// through [controller]: one undo step each, and the autosave.
///
/// Key prefixes: `slide_toolbar` on the toolbar; the rows' own.
class SlideToolbar extends StatelessWidget {
  /// The toolbar for [controller].
  const SlideToolbar({
    required this.controller,
    required this.onImageFromDevice,
    required this.onImageFromQuark,
    required this.onShowShortcuts,
    required this.findOpen,
    required this.onToggleFind,
    this.slidesOpen = true,
    this.onToggleSlides,
    super.key,
  });

  /// Whether the slide list is showing.
  final bool slidesOpen;

  /// Shows or hides the slide list; null, where the slides are a strip
  /// that never hides, leaves the toggle out.
  final VoidCallback? onToggleSlides;

  /// The open presentation.
  final SlideEditorController controller;

  /// Picks a picture on this device to insert.
  final VoidCallback onImageFromDevice;

  /// Picks a picture on the Quark to insert.
  final VoidCallback onImageFromQuark;

  /// Opens the keyboard shortcuts dialog.
  final VoidCallback onShowShortcuts;

  /// Whether the find bar is showing.
  final bool findOpen;

  /// Opens the find bar, or closes it when it is open.
  final VoidCallback onToggleFind;

  /// Whether a window [width] wide folds the toolbar into the phone menus.
  static bool isCompact(double width) =>
      width < QuarkAppBarBottom.collapseBreakpoint;

  /// The height of one row.
  static const double rowHeight = QuarkAppBarBottom.height;

  @override
  Widget build(BuildContext context) {
    if (isCompact(MediaQuery.sizeOf(context).width)) {
      return const SizedBox.shrink();
    }
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        controller,
        controller.tools,
        controller.textEditing,
        AppSettings.instance.apps,
      ]),
      builder: (context, _) {
        final actions = SlideToolbarActions(
          controller,
          onImageFromDevice: onImageFromDevice,
          onImageFromQuark: onImageFromQuark,
          onEditChartData: () => SlideChartDataDialog.edit(context, controller),
        );
        return DecoratedBox(
          key: const ValueKey('slide_toolbar'),
          decoration: BoxDecoration(
            color: tokens.card,
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: rowHeight),
                  child: SlideToolRow(
                    actions: actions,
                    slidesOpen: slidesOpen,
                    onToggleSlides: onToggleSlides,
                    propertiesOpen: controller.propertiesOpen,
                    onToggleProperties: controller.toggleProperties,
                    onShowShortcuts: onShowShortcuts,
                    findOpen: findOpen,
                    onToggleFind: onToggleFind,
                    readOnly: controller.isReadOnly,
                  ),
                ),
                if (!controller.isReadOnly) ...[
                  Divider(height: 1, color: tokens.border),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: rowHeight),
                    child: SlideFormatRow(actions: actions),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
