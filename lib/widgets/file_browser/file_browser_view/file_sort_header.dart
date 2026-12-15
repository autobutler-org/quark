import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_list_leading.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_sort_header_cell.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Column headers above the list view: Name, then one per entry of [columns].
/// `FileBrowserListTile` lays its cells out from the same list and the same
/// [FileListColumn] flexes, so the labels sit over their columns.
///
/// Probe keys: those of [FileSortHeaderCell], one per column shown.
class FileSortHeader extends StatelessWidget {
  const FileSortHeader({
    required this.sortColumn,
    required this.sortDirection,
    required this.onToggleSort,
    required this.showFileSizeAndMenu,
    required this.columns,
    super.key,
  });

  final SortColumn sortColumn;
  final SortDirection sortDirection;
  final ValueChanged<SortColumn> onToggleSort;
  final bool showFileSizeAndMenu;

  /// The columns after Name, in the order they are shown.
  final List<FileListColumn> columns;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      // No vertical padding: each cell is a 48dp tap target on its own.
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
        child: Row(
          children: [
            // Leading icon + horizontalTitleGap placeholder
            SizedBox(width: FileListLeading.size + tokens.spacingSm),
            FileSortHeaderCell(
              label: 'Name',
              column: SortColumn.name,
              sortColumn: sortColumn,
              sortDirection: sortDirection,
              onToggleSort: onToggleSort,
              flex: FileListColumn.nameFlex,
            ),
            for (final column in columns)
              FileSortHeaderCell(
                label: column.label,
                column: column.sortColumn,
                sortColumn: sortColumn,
                sortDirection: sortDirection,
                onToggleSort: onToggleSort,
                flex: FileListColumn.flex,
              ),
            // Trailing menu + horizontalTitleGap placeholder
            if (showFileSizeAndMenu)
              SizedBox(width: kMinInteractiveDimension + tokens.spacingSm),
          ],
        ),
      ),
    );
  }
}
