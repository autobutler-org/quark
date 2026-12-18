import 'package:material_ui/material_ui.dart';

import '../../models/book_notebook_entry.dart';
import '../../theme/quark_tokens.dart';
import '../quark_book_filter_bar/book_filter_chip.dart';

/// Filter chips across the top of `QuarkBookNotebook`: All, Bookmarks,
/// Highlights, and Notes (#4871).
class BookNotebookFilterBar extends StatelessWidget {
  /// Creates the filter chip row with [selected] active.
  const BookNotebookFilterBar({
    required this.selected,
    required this.onSelected,
    super.key,
  });

  /// Currently active notebook filter.
  final BookNotebookFilter selected;

  /// Called when a filter chip is tapped.
  final ValueChanged<BookNotebookFilter> onSelected;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: Wrap(
        spacing: tokens.spacingXs,
        children: [
          for (final filter in BookNotebookFilter.values)
            BookFilterChip(
              key: ValueKey('book_notebook_filter_${filter.name}'),
              label: filter.label,
              selected: filter == selected,
              onPressed: () => onSelected(filter),
            ),
        ],
      ),
    );
  }
}
