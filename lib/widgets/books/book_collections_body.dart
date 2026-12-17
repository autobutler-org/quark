import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/slides/slides_error_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books page's Collections tab (#4895): the load state, the error or
/// disconnected view, an empty state that offers to make the first
/// collection, or the reader's collections as a [QuarkBookCollectionGrid].
///
/// Every state scrolls, so a phone, whose bar has no refresh button, can
/// pull it to refresh (#4150).
///
/// Key prefixes: [QuarkBookCollectionGrid]'s `book_collection_<id>` on each
/// card, `book_collections_new_first` on the empty state's button, and
/// [SlidesErrorView]'s `slides_retry`.
class BookCollectionsBody extends StatelessWidget {
  /// Shows [collections], or the state standing in for them.
  const BookCollectionsBody({
    required this.loading,
    required this.error,
    required this.collections,
    required this.onRetry,
    required this.onOpen,
    required this.onNewCollection,
    this.coverBuilder,
    super.key,
  });

  /// Whether the first listing is still on its way, with nothing to show.
  final bool loading;

  /// The thrown object from the last refresh, not its message.
  final Object? error;

  /// The reader's collections, in order.
  final List<BookCollectionItem> collections;

  /// Called by the error view's retry button.
  final VoidCallback onRetry;

  /// Called with the collection tapped.
  final ValueChanged<BookCollectionItem> onOpen;

  /// Called by the empty state's button, to make a collection.
  final VoidCallback onNewCollection;

  /// Builds a collection's cover image; null draws placeholders.
  final Widget Function(BuildContext context, BookCollectionItem collection)?
  coverBuilder;

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: QuarkLoader());
    final error = this.error;
    if (error != null) {
      return SlidesErrorView(
        error: error,
        action: 'load your collections',
        onRetry: onRetry,
      );
    }
    if (collections.isEmpty) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyStateWidget(
              icon: QuarkIcons.bookmarks,
              headline: 'No collections yet',
              subtext:
                  'A collection keeps books together, such as "Book club" or '
                  '"To read on holiday". The books stay where they are.',
              action: FilledButton.icon(
                key: const ValueKey('book_collections_new_first'),
                onPressed: onNewCollection,
                icon: const Icon(QuarkIcons.add),
                label: const Text('New collection'),
              ),
            ),
          ),
        ],
      );
    }
    return QuarkBookCollectionGrid(
      collections: collections,
      coverBuilder: coverBuilder,
      onOpen: onOpen,
    );
  }
}
