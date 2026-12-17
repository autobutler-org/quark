import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/book_collection_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_collection_card.dart';
import 'quark_book_grid.dart';

/// A scrolling grid of a reader's book collections, each a
/// [QuarkBookCollectionCard], in the order given.
///
/// It takes its columns from [QuarkBookGrid.columnsFor], so a collection's
/// card is as wide as a book's tile beside it: two on a phone, more as the
/// space grows. Rows are built as they scroll into view, each as tall as its
/// tallest name, and the grid always scrolls, so a `RefreshIndicator` around
/// it can pull even a short list.
///
/// Key prefixes: `book_collection_<id>` on each collection's card.
///
/// ```dart
/// QuarkBookCollectionGrid(
///   collections: collections,
///   coverBuilder: (context, c) => Image.network(coverUrl(c)),
///   onOpen: openCollection,
/// );
/// ```
class QuarkBookCollectionGrid extends StatelessWidget {
  /// Lays out [collections] in a grid.
  const QuarkBookCollectionGrid({
    required this.collections,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// The collections, in order.
  final List<BookCollectionItem> collections;

  /// Called with the collection tapped.
  final ValueChanged<BookCollectionItem> onOpen;

  /// Builds a collection's cover image. Null draws every cover as a
  /// placeholder.
  final Widget Function(BuildContext context, BookCollectionItem collection)?
  coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gap = tokens.spacingSm;
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = QuarkBookGrid.columnsFor(
          math.max(0, constraints.maxWidth - 2 * tokens.spacingSm),
        );
        final rows = (collections.length + columns - 1) ~/ columns;
        return ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(tokens.spacingSm),
          itemCount: rows,
          itemBuilder: (context, row) {
            return Padding(
              padding: EdgeInsets.only(bottom: gap),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: gap,
                children: [
                  for (var c = 0; c < columns; c++)
                    Expanded(
                      child: row * columns + c < collections.length
                          ? QuarkBookCollectionCard(
                              collection: collections[row * columns + c],
                              onOpen: onOpen,
                              coverBuilder: coverBuilder,
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
