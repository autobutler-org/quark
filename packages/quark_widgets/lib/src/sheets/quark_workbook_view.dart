import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import 'sheet_tab_strip.dart';

/// A read-only viewer for a multi-sheet spreadsheet workbook: the active
/// sheet built lazily through [sheetBuilder] above a [SheetTabStrip.readOnly]
/// that switches tabs, plus loading, error, and empty states.
///
/// The widget is purely presentational: the caller builds the grid for the
/// selected tab in [sheetBuilder] (so inactive tabs are never built) and owns
/// [selectedIndex], loading, and error states.
///
/// Key prefixes: `workbook_sheet_stage` on the active sheet area,
/// `workbook_view_retry` on the error retry button, and the tab strip's
/// `sheet_tab_<index>`.
///
/// ```dart
/// QuarkWorkbookView(
///   tabNames: controller.tabNames,
///   selectedIndex: controller.selectedIndex,
///   onSelectTab: controller.selectTab,
///   sheetBuilder: (context, index) => DataSheet(
///     key: ObjectKey(controller.tabs[index]),
///     controller: controller.tabs[index].controller,
///     table: controller.tabs[index].table,
///     readOnly: true,
///   ),
/// );
/// ```
class QuarkWorkbookView extends StatelessWidget {
  /// Creates a read-only workbook viewer.
  const QuarkWorkbookView({
    required this.tabNames,
    required this.selectedIndex,
    required this.sheetBuilder,
    this.onSelectTab,
    this.isLoading = false,
    this.error,
    this.onRetry,
    super.key,
  });

  /// The sheet names, in tab order.
  final List<String> tabNames;

  /// The 0-based index of the sheet currently shown.
  final int selectedIndex;

  /// Builds the active sheet for the given 0-based tab index. Called only for
  /// the selected tab so large multi-sheet workbooks stay lazy.
  final IndexedWidgetBuilder sheetBuilder;

  /// Called with a tab's 0-based index when the reader taps another tab.
  final ValueChanged<int>? onSelectTab;

  /// Whether the workbook is currently loading.
  final bool isLoading;

  /// The caller-composed load error; null when loading succeeded.
  final String? error;

  /// Called when Retry is tapped on an error. Null leaves the button out.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (isLoading) return const Center(child: QuarkLoader());
    final error = this.error;
    if (error != null) {
      final onRetry = this.onRetry;
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: "Couldn't open this spreadsheet",
        subtext: error,
        action: onRetry == null
            ? null
            : FilledButton(
                key: const ValueKey('workbook_view_retry'),
                onPressed: onRetry,
                child: const Text('Try again'),
              ),
      );
    }
    if (tabNames.isEmpty) {
      return const EmptyStateWidget(
        icon: QuarkIcons.table_chart_outlined,
        headline: 'This spreadsheet is empty',
        subtext: 'There are no sheets to show.',
      );
    }
    final index = selectedIndex.clamp(0, tabNames.length - 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          key: const ValueKey('workbook_sheet_stage'),
          child: sheetBuilder(context, index),
        ),
        SheetTabStrip.readOnly(
          tabNames: tabNames,
          selectedIndex: index,
          onSelect: onSelectTab ?? (_) {},
        ),
      ],
    );
  }
}
