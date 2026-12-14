import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'sheet_tab_strip/sheet_tab.dart';

/// The row of sheet tabs under a spreadsheet: a leading add button, then one
/// tab per sheet, scrolling sideways when they do not fit.
///
/// It is always shown, even for a one-sheet workbook, so the add button is
/// always there. Every tab is 160 wide, with its name cut short by an
/// ellipsis and a menu button (a ⋮, "Sheet options") pinned to its right
/// edge. Tapping an unselected tab selects it. Tapping the selected tab,
/// long-pressing any tab, or tapping any tab's menu button opens that tab's
/// menu with Rename, Duplicate, Move left, Move right, and Delete. Move left
/// is disabled on the first tab, Move right on the last, and Delete while
/// only one tab remains.
///
/// Narrower than [compactBreakpoint], on a phone, the tabs are chips as wide
/// as their names with the add button after them, and no tab has a menu
/// button: tapping a chip selects it and long-pressing it opens its menu.
///
/// The strip never asks for a name or a confirmation itself: every callback
/// hands the parent the tab's index, and the parent shows its own
/// `QuarkNameDialog` or `ConfirmDeleteDialog` and updates [tabNames] and
/// [selectedIndex]. The one thing the strip does on its own is scroll the
/// selected tab into view when the selection or the tab count changes.
///
/// [SheetTabStrip.readOnly] is the strip for a workbook that cannot change,
/// such as a saved version: no add button and no menus, and tapping a tab
/// only selects it.
///
/// Key prefixes: `sheet_tab_add` on the add button, `sheet_tab_<index>` on
/// each tab, `sheet_tab_menu_button_<index>` on each tab's menu button, and
/// `sheet_tab_menu_<action>` on each menu entry, where the
/// action is `rename`, `duplicate`, `move_left`, `move_right`, or `delete`.
///
/// ```dart
/// SheetTabStrip(
///   tabNames: const ['Sheet 1', 'Budget'],
///   selectedIndex: 0,
///   onSelect: controller.selectSheet,
///   onAdd: controller.addSheet,
///   onRename: (index) => showRenameDialog(index),
///   onDuplicate: controller.duplicateSheet,
///   onMoveLeft: (index) => controller.moveSheet(index, index - 1),
///   onMoveRight: (index) => controller.moveSheet(index, index + 1),
///   onDelete: (index) => confirmDelete(index),
/// );
/// ```
class SheetTabStrip extends StatefulWidget {
  /// Creates the strip over [tabNames] with [selectedIndex] selected.
  const SheetTabStrip({
    required this.tabNames,
    required this.selectedIndex,
    required this.onSelect,
    required VoidCallback this.onAdd,
    required ValueChanged<int> this.onRename,
    required ValueChanged<int> this.onDuplicate,
    required ValueChanged<int> this.onMoveLeft,
    required ValueChanged<int> this.onMoveRight,
    required ValueChanged<int> this.onDelete,
    super.key,
  });

  /// Creates a strip over [tabNames] that only selects: [onSelect] is called
  /// with a tab's index when it is tapped.
  const SheetTabStrip.readOnly({
    required this.tabNames,
    required this.selectedIndex,
    required this.onSelect,
    super.key,
  }) : onAdd = null,
       onRename = null,
       onDuplicate = null,
       onMoveLeft = null,
       onMoveRight = null,
       onDelete = null;

  /// The sheet names, in tab order. Never empty.
  final List<String> tabNames;

  /// The index into [tabNames] of the sheet the editor is showing.
  final int selectedIndex;

  /// Called with a tab's index when an unselected tab is tapped.
  final ValueChanged<int> onSelect;

  /// Called when the add button is tapped. The parent picks the new name.
  /// Null on a [SheetTabStrip.readOnly] strip, which has no add button.
  final VoidCallback? onAdd;

  /// Called with a tab's index when Rename is chosen from its menu.
  final ValueChanged<int>? onRename;

  /// Called with a tab's index when Duplicate is chosen from its menu.
  final ValueChanged<int>? onDuplicate;

  /// Called with a tab's index when Move left is chosen from its menu. Never
  /// called for the first tab.
  final ValueChanged<int>? onMoveLeft;

  /// Called with a tab's index when Move right is chosen from its menu. Never
  /// called for the last tab.
  final ValueChanged<int>? onMoveRight;

  /// Called with a tab's index when Delete is chosen from its menu. Never
  /// called while only one tab remains.
  final ValueChanged<int>? onDelete;

  /// Below this width the tabs are a phone's chips.
  static const double compactBreakpoint = 600;

  @override
  State<SheetTabStrip> createState() => _SheetTabStripState();
}

class _SheetTabStripState extends State<SheetTabStrip> {
  // Scrolling the selected tab into view is the only state here: Flutter
  // needs a handle on the tab's element to find where it is.
  final GlobalKey _selectedKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _revealSelected();
  }

  @override
  void didUpdateWidget(SheetTabStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex ||
        oldWidget.tabNames.length != widget.tabNames.length) {
      _revealSelected();
    }
  }

  void _revealSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = _selectedKey.currentContext;
      if (context != null) Scrollable.ensureVisible(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final names = widget.tabNames;
    final last = names.length - 1;

    final onAdd = widget.onAdd;
    final editable = onAdd != null;
    final add = IconButton(
      key: const ValueKey('sheet_tab_add'),
      tooltip: 'Add sheet',
      icon: const Icon(QuarkIcons.add),
      color: tokens.secondaryForeground,
      onPressed: onAdd,
    );

    return Container(
      // A tab's touch target is the strip's height under its hairline, so
      // that is the 48dp minimum (#2605).
      height: kMinInteractiveDimension + 1,
      decoration: BoxDecoration(
        color: tokens.sidebar,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact =
              constraints.maxWidth < SheetTabStrip.compactBreakpoint;
          final tabs = SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: compact
                ? EdgeInsets.symmetric(horizontal: tokens.spacingSm)
                : null,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: compact ? tokens.spacingSm : 0,
              children: [
                for (var i = 0; i < names.length; i++)
                  KeyedSubtree(
                    key: i == widget.selectedIndex ? _selectedKey : null,
                    child: SheetTab(
                      index: i,
                      name: names[i],
                      isSelected: i == widget.selectedIndex,
                      compact: compact,
                      hasMenu: editable,
                      onSelect: () => widget.onSelect(i),
                      onRename: () => widget.onRename?.call(i),
                      onDuplicate: () => widget.onDuplicate?.call(i),
                      onMoveLeft: i > 0
                          ? () => widget.onMoveLeft?.call(i)
                          : null,
                      onMoveRight: i < last
                          ? () => widget.onMoveRight?.call(i)
                          : null,
                      onDelete: names.length > 1
                          ? () => widget.onDelete?.call(i)
                          : null,
                    ),
                  ),
              ],
            ),
          );
          return Row(
            children: [
              if (editable && !compact) add,
              Expanded(child: tabs),
              if (editable && compact) add,
            ],
          );
        },
      ),
    );
  }
}
