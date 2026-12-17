import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/quark_sheet.dart';
import '../models/book_collection_item.dart';
import '../theme/quark_tokens.dart';

/// The body of the **Add to collection** bottom sheet: the reader's book
/// collections, each with a check when the books being added are already in
/// it, then **New collection** at the bottom and a **Done** button.
///
/// It never loads and never changes a collection. The collections,
/// [checkedIds], [isLoading] and [error] come in; a tap on a collection
/// calls [onToggle] with whether it should now hold the books, and the caller
/// adds or removes them and passes the new checks back. Ids in [busyIds] show
/// a spinner in place of their check and ignore taps while the caller waits
/// on them. Show it with [showQuarkSheet], which gives it its title, close
/// button and height cap.
///
/// Every row is a full-width, two-line tap target, and the check is drawn beside the name rather than only colored, so it reads
/// without color.
///
/// Key prefixes: `book_collection_sheet_<id>` on each collection's row,
/// `book_collection_sheet_new` on **New collection**,
/// `book_collection_sheet_retry` on the retry button (shown only with an
/// [error] and an [onRetry]), and `book_collection_sheet_done` on Done.
///
/// ```dart
/// showQuarkSheet<void>(
///   context,
///   title: 'Add to collection',
///   builder: (sheetContext) => QuarkBookCollectionSheet(
///     collections: collections,
///     checkedIds: {'3'},
///     onToggle: (collection, checked) => setIn(collection, checked),
///     onNewCollection: askForName,
///     onDone: () => Navigator.of(sheetContext).pop(),
///   ),
/// );
/// ```
class QuarkBookCollectionSheet extends StatelessWidget {
  /// Lists [collections], checking those in [checkedIds].
  const QuarkBookCollectionSheet({
    required this.collections,
    required this.onToggle,
    required this.onNewCollection,
    required this.onDone,
    this.checkedIds = const {},
    this.busyIds = const {},
    this.isLoading = false,
    this.error,
    this.onRetry,
    super.key,
  });

  /// The reader's collections, in order.
  final List<BookCollectionItem> collections;

  /// The ids of the collections that already hold the books.
  final Set<String> checkedIds;

  /// The ids of the collections a change is on its way to; their rows show
  /// a spinner and take no taps.
  final Set<String> busyIds;

  /// Whether the collections and their checks are still loading, which
  /// shows a spinner in place of the list.
  final bool isLoading;

  /// A sentence for a load that failed, or null; the page writes it.
  final String? error;

  /// Called by the retry button under [error]. Null leaves the button out.
  final VoidCallback? onRetry;

  /// Called with a tapped collection and whether it should now hold the
  /// books: true for an unchecked one, false for a checked one.
  final void Function(BookCollectionItem collection, bool checked) onToggle;

  /// Called by **New collection**, to ask for a name and put the books in
  /// it.
  final VoidCallback onNewCollection;

  /// Called by **Done**, usually to close the sheet.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onRetry = this.onRetry;
    final padding = EdgeInsets.symmetric(horizontal: tokens.spacingMd);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else if (error != null)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(error, textAlign: TextAlign.center),
                if (onRetry != null) ...[
                  SizedBox(height: tokens.spacingSm),
                  TextButton(
                    key: const ValueKey('book_collection_sheet_retry'),
                    onPressed: onRetry,
                    child: const Text('Try again'),
                  ),
                ],
              ],
            ),
          )
        else ...[
          if (collections.isEmpty)
            Padding(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: Text(
                'You have no collections yet. Make one to keep books '
                'together, such as "Book club".',
                style: TextStyle(color: tokens.mutedForeground),
              ),
            ),
          for (final collection in collections)
            ListTile(
              key: ValueKey('book_collection_sheet_${collection.id}'),
              contentPadding: padding,
              selected: checkedIds.contains(collection.id),
              leading: busyIds.contains(collection.id)
                  ? const SizedBox.square(
                      dimension: 24,
                      child: QuarkLoader(size: 20),
                    )
                  : Icon(
                      checkedIds.contains(collection.id)
                          ? QuarkIcons.check_circle_outline
                          : QuarkIcons.radio_button_unchecked,
                      color: checkedIds.contains(collection.id)
                          ? tokens.primary
                          : tokens.mutedForeground,
                    ),
              title: Text(
                collection.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(collection.countLabel),
              onTap: busyIds.contains(collection.id)
                  ? null
                  : () => onToggle(
                      collection,
                      !checkedIds.contains(collection.id),
                    ),
            ),
          ListTile(
            key: const ValueKey('book_collection_sheet_new'),
            contentPadding: padding,
            leading: Icon(QuarkIcons.add, color: tokens.primary),
            title: const Text('New collection'),
            onTap: onNewCollection,
          ),
        ],
        Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: FilledButton.icon(
            key: const ValueKey('book_collection_sheet_done'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(kMinInteractiveDimension),
            ),
            onPressed: onDone,
            icon: const Icon(QuarkIcons.check, size: 18),
            label: const Text('Done'),
          ),
        ),
      ],
    );
  }
}
