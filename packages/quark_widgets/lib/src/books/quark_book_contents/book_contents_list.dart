import 'package:material_ui/material_ui.dart';

import '../../models/book_contents_entry.dart';
import '../../theme/quark_tokens.dart';
import 'book_contents_row.dart';

/// The inside of `QuarkBookContents`: every entry, nested ones indented,
/// the current one marked and scrolled into view when the list is first
/// shown. Stateful only for that scroll.
///
/// Key prefixes: `book_contents_entry_<n>` and `book_contents_empty`.
class BookContentsList extends StatefulWidget {
  /// Creates the list of [entries].
  const BookContentsList({
    required this.entries,
    required this.currentChapter,
    required this.onSelect,
    super.key,
  });

  /// The book's table of contents.
  final List<BookContentsEntry> entries;

  /// The chapter the reader is in.
  final int currentChapter;

  /// Called with the entry tapped.
  final ValueChanged<BookContentsEntry> onSelect;

  @override
  State<BookContentsList> createState() => _BookContentsListState();
}

class _BookContentsListState extends State<BookContentsList> {
  final _currentKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final current = _currentKey.currentContext;
      // A jump, not an animation: the reader sees where they are at once.
      if (mounted && current != null) {
        Scrollable.ensureVisible(current, alignment: 0.3);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final flat = BookContentsEntry.flatten(widget.entries);
    if (flat.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Text(
          "This book doesn't have a table of contents.",
          key: const ValueKey('book_contents_empty'),
          style: theme.textTheme.bodyLarge?.copyWith(
            color: tokens.secondaryForeground,
          ),
        ),
      );
    }
    final current = BookContentsEntry.currentIn(flat, widget.currentChapter);
    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, item) in flat.indexed)
            BookContentsRow(
              key: index == current
                  ? _currentKey
                  : ValueKey('book_contents_row_$index'),
              tapKey: ValueKey('book_contents_entry_$index'),
              title: item.entry.title,
              depth: item.depth,
              isCurrent: index == current,
              onTap: item.entry.chapter < 0
                  ? null
                  : () => widget.onSelect(item.entry),
            ),
        ],
      ),
    );
  }
}
