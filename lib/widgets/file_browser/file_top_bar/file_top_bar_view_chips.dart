import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_columns_button.dart';
import 'package:quark/widgets/file_browser/file_top_bar/view_grouping_copy.dart';
import 'package:quark/widgets/file_browser/file_top_bar/view_grouping_help_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The wide layout's list/grid switch, device-grouping toggle, and column
/// picker.
///
/// Probe keys: `bar_segment_list`, `bar_segment_grid`,
/// `file_top_bar_grouping`, and `file_top_bar_grouping_help`, plus those of
/// [FileTopBarColumnsButton].
class FileTopBarViewChips extends StatelessWidget {
  const FileTopBarViewChips({
    required this.viewMode,
    required this.isUnifiedView,
    required this.onViewModeChanged,
    required this.onToggleUnifiedView,
    this.columns = const {},
    this.onColumnToggled,
    super.key,
  });

  final FileBrowserViewMode viewMode;
  final bool isUnifiedView;
  final ValueChanged<FileBrowserViewMode> onViewModeChanged;
  final VoidCallback onToggleUnifiedView;

  /// The list columns currently shown.
  final Set<FileListColumn> columns;

  /// Shows or hides a list column. Null disables the picker.
  final FileListColumnToggle? onColumnToggled;

  @override
  Widget build(BuildContext context) {
    final showTree = !QuarkSplitView.isCollapsed(context);
    final effectiveMode = !showTree && viewMode == FileBrowserViewMode.tree
        ? FileBrowserViewMode.list
        : viewMode;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: QuarkTokens.of(context).spacingXs,
      children: [
        QuarkBarSegmentedToggle(
          segments: const [
            QuarkBarSegment(
              id: 'list',
              icon: QuarkIcons.view_list_rounded,
              label: 'List',
            ),
            QuarkBarSegment(
              id: 'grid',
              icon: QuarkIcons.grid_view,
              label: 'Grid',
            ),
          ],
          selectedId: effectiveMode.id,
          onSelected: (id) => onViewModeChanged(FileBrowserViewMode.parse(id)),
        ),
        QuarkBarChip(
          key: const ValueKey('file_top_bar_grouping'),
          icon: isUnifiedView
              ? QuarkIcons.folder_copy_outlined
              : QuarkIcons.device_hub_outlined,
          label: isUnifiedView ? 'Unified' : 'Per-device',
          tooltip: ViewGroupingCopy.forMode(isUnified: isUnifiedView),
          onPressed: onToggleUnifiedView,
          active: isUnifiedView,
        ),
        const ViewGroupingHelpButton(),
        FileTopBarColumnsButton(
          columns: columns,
          onColumnToggled: onColumnToggled,
        ),
      ],
    );
  }
}
