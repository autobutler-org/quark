import 'package:material_ui/material_ui.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books bar's sort chip: it names the order the books are in and opens
/// a menu of the others, with the current one checked.
///
/// Key prefixes: `books_sort` on the chip, and `books_sort_<id>` on each
/// entry, where the id is [BookSort.id].
class BooksSortMenu extends StatelessWidget {
  /// Offers every [BookSort], with [sort] checked.
  const BooksSortMenu({required this.sort, required this.onSort, super.key});

  /// The order the books are in now.
  final BookSort sort;

  /// Called with the order chosen.
  final ValueChanged<BookSort> onSort;

  @override
  Widget build(BuildContext context) => QuarkBarMenuButton(
    buttonKey: const ValueKey('books_sort'),
    icon: QuarkIcons.sort,
    label: sort.label,
    tooltip: 'Sort books',
    menuChildren: [
      for (final s in BookSort.values)
        MenuItemButton(
          key: ValueKey('books_sort_${s.id}'),
          // Every entry keeps the check's room, so the words line up.
          leadingIcon: Visibility.maintain(
            visible: s == sort,
            child: const Icon(QuarkIcons.check),
          ),
          onPressed: () => onSort(s),
          child: Text(s.label),
        ),
    ],
  );
}
