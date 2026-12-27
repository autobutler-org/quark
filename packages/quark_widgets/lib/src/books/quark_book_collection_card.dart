import 'package:material_ui/material_ui.dart';

import '../models/book_collection_item.dart';
import '../theme/quark_tokens.dart';
import 'book_cover_pile.dart';

/// One of a reader's book collections as a card: a cover from one of its
/// books on a small pile, so it reads as several books, and the collection's
/// name and how many books it holds under it.
///
/// The cover image comes from [coverBuilder], asked only when
/// [BookCollectionItem.hasCover]; otherwise `QuarkBookCover`'s placeholder
/// shows the collection's name. The whole card is one tap target, read by a
/// screen reader as the name and the count. Nothing animates, so reduced
/// motion needs nothing here.
///
/// Key prefix: `book_collection_<id>` on the tappable card.
///
/// ```dart
/// QuarkBookCollectionCard(
///   collection: BookCollectionItem(id: '3', name: 'Book club', bookCount: 4),
///   coverBuilder: (context, c) => Image.network(coverUrl(c)),
///   onOpen: openCollection,
/// );
/// ```
class QuarkBookCollectionCard extends StatelessWidget {
  /// Shows [collection], calling [onOpen] with it when tapped.
  const QuarkBookCollectionCard({
    required this.collection,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// The collection to show.
  final BookCollectionItem collection;

  /// Called with [collection] when the card is tapped.
  final ValueChanged<BookCollectionItem> onOpen;

  /// Builds the collection's cover image; asked only when
  /// [BookCollectionItem.hasCover]. Null draws the placeholder.
  final Widget Function(BuildContext context, BookCollectionItem collection)?
  coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final collection = this.collection;
    final coverBuilder = this.coverBuilder;
    final radius = BorderRadius.circular(tokens.radiusMd);
    return Semantics(
      button: true,
      label: '${collection.name}, ${collection.countLabel}',
      excludeSemantics: true,
      onTap: () => onOpen(collection),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('book_collection_${collection.id}'),
          borderRadius: radius,
          onTap: () => onOpen(collection),
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingXs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                BookCoverPile(
                  title: collection.name,
                  coverBuilder: collection.hasCover && coverBuilder != null
                      ? (context) => coverBuilder(context, collection)
                      : null,
                ),
                SizedBox(height: tokens.spacingSm),
                Text(
                  collection.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: tokens.foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  collection.countLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
