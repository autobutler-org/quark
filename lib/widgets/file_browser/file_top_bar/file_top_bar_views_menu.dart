import 'package:material_ui/material_ui.dart';
import 'package:quark/models/file_browser_view_mode.dart';
import 'package:quark/models/file_list_column.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/widgets/file_browser/file_top_bar/view_grouping_copy.dart';
import 'package:quark/widgets/file_browser/file_top_bar/view_grouping_help_button.dart';
import 'package:quark/widgets/file_browser/file_top_bar/top_bar_menu_radio_item.dart';
import 'package:quark/widgets/file_browser/file_top_bar/top_bar_menu_section_header.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart' show QuarkSplitView;

/// What the compact layout's labeled Views menu holds: everything the wide
/// layout spreads across the path row — device filter, layout, list columns
/// and grouping.
/// The menu itself, and the chip that opens it, belong to the bar's
/// `QuarkAppBarBottom`.
///
/// Every row is at least 48dp tall: no compact density (#2605).
///
/// Probe keys: `file_top_bar_views_list`, `file_top_bar_views_grid`,
/// `file_top_bar_views_tree` (wide screens only), and
/// `file_top_bar_views_grouping` (the Per-device switch, on while the
/// per-device view is), `file_top_bar_grouping_help` for the
/// grouping's (i), plus `file_top_bar_views_column_<name>` for
/// each column's checkbox — `file_top_bar_views_column_kind`,
/// `file_top_bar_views_column_modified`, `file_top_bar_views_column_device`
/// and `file_top_bar_views_column_size`.
class FileTopBarViewsMenu extends StatelessWidget {
  const FileTopBarViewsMenu({
    required this.viewMode,
    required this.isUnifiedView,
    required this.onViewModeChanged,
    required this.onToggleUnifiedView,
    this.devices,
    this.activeDevicePaths,
    this.onDeviceToggled,
    this.columns = const {},
    this.onColumnToggled,
    super.key,
  });

  final FileBrowserViewMode viewMode;
  final bool isUnifiedView;
  final ValueChanged<FileBrowserViewMode> onViewModeChanged;
  final VoidCallback onToggleUnifiedView;
  final List<StorageDevice>? devices;
  final Set<String>? activeDevicePaths;
  final ValueChanged<String>? onDeviceToggled;

  /// The list columns currently shown.
  final Set<FileListColumn> columns;

  /// Shows or hides a list column. Null disables the checkboxes.
  final FileListColumnToggle? onColumnToggled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasDeviceFilter = devices != null && devices!.length > 1;
    final onColumnToggled = this.onColumnToggled;
    final showTree = !QuarkSplitView.isCollapsed(context);
    final effectiveMode = !showTree && viewMode == FileBrowserViewMode.tree
        ? FileBrowserViewMode.list
        : viewMode;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasDeviceFilter) ...[
          const TopBarMenuSectionHeader(title: 'Filter devices'),
          ...devices!.map((device) {
            final isSelected =
                activeDevicePaths?.contains(device.devicePath) ?? true;
            final label = device.name.isNotEmpty
                ? device.name
                : device.mountPoint;
            return CheckboxListTile(
              value: isSelected,
              dense: true,
              title: Text(label, style: const TextStyle(fontSize: 14)),
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: onDeviceToggled != null
                  ? (_) => onDeviceToggled!(device.devicePath)
                  : null,
            );
          }),
          const Divider(height: 1, indent: 16, endIndent: 16),
        ],

        const TopBarMenuSectionHeader(title: 'Layout'),
        TopBarMenuRadioItem(
          key: const ValueKey('file_top_bar_views_list'),
          icon: QuarkIcons.view_list_rounded,
          label: 'List',
          selected: effectiveMode == FileBrowserViewMode.list,
          onTap: () {
            if (effectiveMode != FileBrowserViewMode.list) {
              onViewModeChanged(FileBrowserViewMode.list);
            }
          },
        ),
        TopBarMenuRadioItem(
          key: const ValueKey('file_top_bar_views_grid'),
          icon: QuarkIcons.grid_view,
          label: 'Grid',
          selected: effectiveMode == FileBrowserViewMode.grid,
          onTap: () {
            if (effectiveMode != FileBrowserViewMode.grid) {
              onViewModeChanged(FileBrowserViewMode.grid);
            }
          },
        ),
        if (showTree)
          TopBarMenuRadioItem(
            key: const ValueKey('file_top_bar_views_tree'),
            icon: QuarkIcons.account_tree_rounded,
            label: 'Tree',
            selected: effectiveMode == FileBrowserViewMode.tree,
            onTap: () {
              if (effectiveMode != FileBrowserViewMode.tree) {
                onViewModeChanged(FileBrowserViewMode.tree);
              }
            },
          ),
        const Divider(height: 1, indent: 16, endIndent: 16),

        const TopBarMenuSectionHeader(title: 'Columns'),
        for (final column in FileListColumn.values)
          CheckboxListTile(
            key: ValueKey('file_top_bar_views_column_${column.name}'),
            value: columns.contains(column),
            dense: true,
            title: Text(column.label, style: const TextStyle(fontSize: 14)),
            controlAffinity: ListTileControlAffinity.leading,
            onChanged: onColumnToggled == null
                ? null
                : (visible) => onColumnToggled(column, visible ?? false),
          ),
        const Divider(height: 1, indent: 16, endIndent: 16),

        const Row(
          children: [
            Expanded(child: TopBarMenuSectionHeader(title: 'Grouping')),
            ViewGroupingHelpButton(),
          ],
        ),
        // One toggle with the row's text as its label, rather than a row and
        // an unlabeled switch inside it (#2603). The label names one fixed
        // mode and the switch says whether it is on, so the two never
        // disagree: a label that followed the mode read "Per-device", off,
        // while the per-device view was on screen (#3939).
        SwitchListTile.adaptive(
          key: const ValueKey('file_top_bar_views_grouping'),
          dense: true,
          secondary: Icon(
            QuarkIcons.device_hub_outlined,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
          title: const Text('Per-device', style: TextStyle(fontSize: 14)),
          subtitle: Text(
            ViewGroupingCopy.perDevice,
            style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
          ),
          value: !isUnifiedView,
          onChanged: (_) => onToggleUnifiedView(),
        ),
      ],
    );
  }
}
