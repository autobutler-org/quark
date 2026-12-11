import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo grid's sort control (#2509): one bar button that opens a menu of
/// the six date taken/date added/name x ascending/descending combinations,
/// rather than two separate bar widgets that overflow the actions row on a
/// phone.
///
/// Given [onCustomOrder], an album's menu starts with a "Custom" row, its
/// own order, the one its photos were dragged into (#4194), checked while
/// [customOrder] is: then no other row is, and picking one leaves it.
///
/// Given [onStackingChanged], the menu ends with a check row, "Stack bursts
/// and RAW+JPEG", that folds them into one tile or shows every photo (#4184):
/// how the grid shows the library, beside how it orders it.
///
/// Key prefixes: `photos_sort` on the button, `photos_sort_option_<id>` on
/// each menu row (`taken_desc`, `taken_asc`, `added_desc`, `added_asc`,
/// `name_asc`, `name_desc`, and `custom`), and `photos_sort_stacks` on the
/// stacking row.
class PhotoSortButton extends StatelessWidget {
  /// Creates the sort button showing [sortField]/[sortOrder] as the current
  /// choice, calling [onChanged] with the option the user picks.
  const PhotoSortButton({
    required this.sortField,
    required this.sortOrder,
    required this.onChanged,
    this.stacking = false,
    this.onStackingChanged,
    this.customOrder = false,
    this.onCustomOrder,
    super.key,
  });

  /// The field the grid currently orders by.
  final PhotoSortField sortField;

  /// The direction [sortField] currently orders in.
  final PhotoSortOrder sortOrder;

  /// Called with the field and order the user chose from the menu.
  final void Function(PhotoSortField field, PhotoSortOrder order) onChanged;

  /// Whether the grid folds bursts and RAW+JPEG pairs into one tile, which
  /// checks the stacking row.
  final bool stacking;

  /// Called with the stacking the user switched to. Null leaves the row out.
  final ValueChanged<bool>? onStackingChanged;

  /// Whether the album showing is in its custom order, which checks the
  /// Custom row instead of [sortField] and [sortOrder].
  final bool customOrder;

  /// Called when the Custom row is picked. Null leaves the row out: only an
  /// album the account arranges has one.
  final VoidCallback? onCustomOrder;

  static const _options = [
    (
      id: 'taken_desc',
      label: 'Taken, newest first',
      field: PhotoSortField.taken,
      order: PhotoSortOrder.desc,
    ),
    (
      id: 'taken_asc',
      label: 'Taken, oldest first',
      field: PhotoSortField.taken,
      order: PhotoSortOrder.asc,
    ),
    (
      id: 'added_desc',
      label: 'Added, newest first',
      field: PhotoSortField.added,
      order: PhotoSortOrder.desc,
    ),
    (
      id: 'added_asc',
      label: 'Added, oldest first',
      field: PhotoSortField.added,
      order: PhotoSortOrder.asc,
    ),
    (
      id: 'name_asc',
      label: 'Name (A-Z)',
      field: PhotoSortField.name,
      order: PhotoSortOrder.asc,
    ),
    (
      id: 'name_desc',
      label: 'Name (Z-A)',
      field: PhotoSortField.name,
      order: PhotoSortOrder.desc,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return MenuAnchor(
      style: const MenuStyle(minimumSize: WidgetStatePropertyAll(Size(200, 0))),
      menuChildren: [
        if (onCustomOrder case final onCustomOrder?)
          MenuItemButton(
            key: const ValueKey('photos_sort_option_custom'),
            onPressed: onCustomOrder,
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.custom_order),
              trailing: customOrder
                  ? Icon(QuarkIcons.check, color: tokens.primary)
                  : null,
              label: const Text('Custom'),
            ),
          ),
        for (final option in _options)
          MenuItemButton(
            key: ValueKey('photos_sort_option_${option.id}'),
            onPressed: () => onChanged(option.field, option.order),
            child: quarkMenuLabel(
              leading: Icon(_iconFor(option.field)),
              trailing:
                  !customOrder &&
                      option.field == sortField &&
                      option.order == sortOrder
                  ? Icon(QuarkIcons.check, color: tokens.primary)
                  : null,
              label: Text(option.label),
            ),
          ),
        if (onStackingChanged case final onStackingChanged?) ...[
          const Divider(height: 1),
          MenuItemButton(
            key: const ValueKey('photos_sort_stacks'),
            onPressed: () => onStackingChanged(!stacking),
            child: quarkMenuLabel(
              leading: const Icon(QuarkIcons.photo_stack),
              trailing: stacking
                  ? Icon(QuarkIcons.check, color: tokens.primary)
                  : null,
              label: const Text('Stack bursts and RAW+JPEG'),
            ),
          ),
        ],
      ],
      builder: (context, controller, _) => QuarkBarIconButton(
        key: const ValueKey('photos_sort'),
        icon: customOrder ? QuarkIcons.custom_order : _iconFor(sortField),
        tooltip: 'Sort',
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }

  static IconData _iconFor(PhotoSortField field) => switch (field) {
    PhotoSortField.taken => QuarkIcons.camera_alt_outlined,
    PhotoSortField.added => QuarkIcons.schedule_rounded,
    PhotoSortField.name => QuarkIcons.sort_by_alpha,
    PhotoSortField.custom => QuarkIcons.custom_order,
  };
}
