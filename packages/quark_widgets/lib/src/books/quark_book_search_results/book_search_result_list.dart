import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../models/book_search_hit.dart';
import '../../theme/quark_tokens.dart';
import 'book_search_chapter_header.dart';
import 'book_search_error.dart';
import 'book_search_result_row.dart';

/// One row entry inside [BookSearchResultList]: either a chapter heading or a
/// hit row.
sealed class BookSearchListItem {
  const BookSearchListItem();
}

/// A chapter title grouping the hits that follow it.
class BookSearchChapterItem extends BookSearchListItem {
  /// Creates a chapter heading entry for group [groupIndex].
  const BookSearchChapterItem({required this.groupIndex, required this.title});

  /// Zero-based index of this chapter group in the result list.
  final int groupIndex;

  /// Display title of the chapter.
  final String title;
}

/// A search hit row referencing index [hitIndex] in the results list.
class BookSearchHitItem extends BookSearchListItem {
  /// Creates a hit entry for [hit] at [hitIndex].
  const BookSearchHitItem({required this.hitIndex, required this.hit});

  /// Zero-based index of [hit] in the full search results list.
  final int hitIndex;

  /// The match to render.
  final BookSearchHit hit;
}

/// Scrollable list of search hits grouped under their chapter titles, with
/// scroll-triggered pagination for further pages.
///
/// Key prefixes: `book_search_chapter_<n>` on each chapter header,
/// `book_search_result_<n>` on each hit row, and `book_search_loading_more` on
/// the pagination loader.
class BookSearchResultList extends StatelessWidget {
  /// Creates the grouped result list.
  const BookSearchResultList({
    required this.results,
    required this.scrollController,
    required this.onSelect,
    this.activeIndex,
    this.hasMore = false,
    this.isLoadingMore = false,
    this.loadMoreError,
    this.onLoadMore,
    this.onRetry,
    super.key,
  });

  /// Remaining scroll extent (in logical pixels) at which [onLoadMore] fires.
  static const double loadMoreThreshold = 200;

  /// The search hits in reading order.
  final List<BookSearchHit> results;

  /// Scroll controller attached to the list.
  final ScrollController scrollController;

  /// Called with the index in [results] when a hit is tapped.
  final ValueChanged<int> onSelect;

  /// Index of the currently active match, or null.
  final int? activeIndex;

  /// Whether further pages can be loaded.
  final bool hasMore;

  /// Whether the next page is currently loading.
  final bool isLoadingMore;

  /// Error from loading the next page, if any.
  final String? loadMoreError;

  /// Called when scrolling approaches the bottom while [hasMore] is true.
  final VoidCallback? onLoadMore;

  /// Called when Retry is tapped on [loadMoreError].
  final VoidCallback? onRetry;

  List<BookSearchListItem> _groupItems() {
    final items = <BookSearchListItem>[];
    int? lastChapterIndex;
    String? lastChapterTitle;
    var groupIndex = 0;
    for (final (index, hit) in results.indexed) {
      final title = hit.chapter.isNotEmpty
          ? hit.chapter
          : 'Chapter ${hit.locator.chapter + 1}';
      if (hit.locator.chapter != lastChapterIndex ||
          title != lastChapterTitle) {
        items.add(
          BookSearchChapterItem(groupIndex: groupIndex++, title: title),
        );
        lastChapterIndex = hit.locator.chapter;
        lastChapterTitle = title;
      }
      items.add(BookSearchHitItem(hitIndex: index, hit: hit));
    }
    return items;
  }

  bool _onScrollNotification(ScrollNotification notification) {
    final onLoadMore = this.onLoadMore;
    if (onLoadMore != null &&
        hasMore &&
        !isLoadingMore &&
        loadMoreError == null &&
        notification.metrics.extentAfter < loadMoreThreshold) {
      onLoadMore();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final items = _groupItems();
    final hasFooter = isLoadingMore || loadMoreError != null;
    final totalCount = items.length + (hasFooter ? 1 : 0);

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView.builder(
        controller: scrollController,
        itemCount: totalCount,
        itemBuilder: (context, index) {
          if (index == items.length) {
            if (isLoadingMore) {
              return Padding(
                key: const ValueKey('book_search_loading_more'),
                padding: EdgeInsets.all(tokens.spacingMd),
                child: const Center(child: QuarkLoader(size: 20)),
              );
            }
            return BookSearchError(error: loadMoreError!, onRetry: onRetry);
          }
          return switch (items[index]) {
            BookSearchChapterItem(:final groupIndex, :final title) =>
              BookSearchChapterHeader(
                key: ValueKey('book_search_chapter_$groupIndex'),
                title: title,
              ),
            BookSearchHitItem(:final hitIndex, :final hit) =>
              BookSearchResultRow(
                key: ValueKey('book_search_result_$hitIndex'),
                hit: hit,
                isActive: hitIndex == activeIndex,
                onTap: () => onSelect(hitIndex),
              ),
          };
        },
      ),
    );
  }
}
