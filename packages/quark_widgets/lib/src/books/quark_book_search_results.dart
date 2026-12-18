import 'package:material_ui/material_ui.dart';

import '../models/book_search_hit.dart';
import 'quark_book_search_results/book_search_body.dart';
import 'quark_book_search_results/book_search_stepper_bar.dart';
import 'quark_reader_panel.dart';

/// In-book search results beside the page, in a [QuarkReaderPanel]: a bottom
/// sheet on a phone and a side panel on a wide screen (#4876).
///
/// Renders a search field, explicit loading, error, and "No matches" states,
/// and [results] grouped under their chapter titles with each match in bold.
/// While [hasMore] is true, the count reads `<n>+ matches` (such as
/// `200+ matches`) and scrolling near the end invokes [onLoadMore].
///
/// When the panel is closed while a match at [activeIndex] is active, a compact
/// navigation strip above [page] offers previous and next buttons to step
/// through matches without reopening the list, a button to reopen the list, and
/// a close button to clear the search. Nothing animates, so no reduced-motion
/// handling is required.
///
/// Key prefixes: `book_search_panel` on the panel, `book_search_close` on its
/// close button, `book_search_field` on the input, `book_search_clear` on the
/// input's clear button, `book_search_count` on the match count,
/// `book_search_chapter_<n>` on each chapter group header,
/// `book_search_result_<n>` on each result row, `book_search_empty` on the
/// no-matches message, `book_search_hint` on the short-query hint,
/// `book_search_error` on error copy, `book_search_retry` on Retry,
/// `book_search_loading_more` on the pagination loader, and
/// `book_search_stepper` / `book_search_reopen` / `book_search_previous` /
/// `book_search_next` / `book_search_dismiss` on the match-stepping strip.
///
/// ```dart
/// QuarkBookSearchResults(
///   isOpen: controller.searchOpen,
///   page: QuarkBookView(...),
///   query: controller.searchQuery,
///   results: controller.searchHits,
///   hasSearched: controller.hasSearched,
///   isLoading: controller.isSearching,
///   isLoadingMore: controller.isLoadingMoreSearch,
///   hasMore: controller.hasMoreSearch,
///   activeIndex: controller.activeSearchIndex,
///   onQueryChanged: controller.setSearchQuery,
///   onSelect: controller.selectSearchHit,
///   onClose: controller.closeSearch,
///   onPrevious: controller.previousSearchMatch,
///   onNext: controller.nextSearchMatch,
///   onReopen: controller.openSearch,
///   onDismissSearch: controller.clearSearch,
/// );
/// ```
class QuarkBookSearchResults extends StatelessWidget {
  /// Creates the in-book search panel beside [page].
  const QuarkBookSearchResults({
    required this.isOpen,
    required this.page,
    required this.query,
    required this.results,
    required this.onQueryChanged,
    required this.onSelect,
    required this.onClose,
    this.title = 'Search in book',
    this.hasSearched = false,
    this.isLoading = false,
    this.isLoadingMore = false,
    this.hasMore = false,
    this.error,
    this.emptyMessage = 'No matches',
    this.activeIndex,
    this.minQueryLength = 2,
    this.onQuerySubmitted,
    this.onLoadMore,
    this.onRetry,
    this.onPrevious,
    this.onNext,
    this.onReopen,
    this.onDismissSearch,
    super.key,
  });

  /// The most of a phone's height the search sheet takes.
  static const double maxHeightFactor = 0.7;

  /// Whether the search results panel shows.
  final bool isOpen;

  /// The book page beside or above the panel.
  final Widget page;

  /// The current search query text.
  final String query;

  /// Loaded search hits in reading order.
  final List<BookSearchHit> results;

  /// Called when the reader edits or clears the search field.
  final ValueChanged<String> onQueryChanged;

  /// Called with the index in [results] when a result row is tapped.
  final ValueChanged<int> onSelect;

  /// Called when the panel's close button is tapped.
  final VoidCallback onClose;

  /// The panel's heading.
  final String title;

  /// Whether a search has completed for [query].
  final bool hasSearched;

  /// Whether the initial page of results is loading.
  final bool isLoading;

  /// Whether an additional page of results is loading.
  final bool isLoadingMore;

  /// Whether further pages remain to be loaded.
  final bool hasMore;

  /// Caller-formatted error sentence, or null.
  final String? error;

  /// Message shown when [hasSearched] is true and [results] is empty.
  final String emptyMessage;

  /// Zero-based index of the currently active match in [results], or null.
  final int? activeIndex;

  /// Minimum non-whitespace character count before searching.
  final int minQueryLength;

  /// Called when the reader submits the query from the keyboard.
  final ValueChanged<String>? onQuerySubmitted;

  /// Called when the list nears the bottom while [hasMore] is true.
  final VoidCallback? onLoadMore;

  /// Called when Retry is tapped after an error.
  final VoidCallback? onRetry;

  /// Called when Previous match is tapped in the compact stepper strip.
  final VoidCallback? onPrevious;

  /// Called when Next match is tapped in the compact stepper strip.
  final VoidCallback? onNext;

  /// Called when the stepper strip's query/count is tapped to reopen results.
  final VoidCallback? onReopen;

  /// Called when the stepper strip's close button is tapped to clear search.
  final VoidCallback? onDismissSearch;

  @override
  Widget build(BuildContext context) {
    final active = activeIndex;
    final showStepper =
        !isOpen &&
        active != null &&
        active >= 0 &&
        active < results.length &&
        (onPrevious != null || onNext != null);

    // Keep the page keyed in the Column so showing or hiding the stepper bar
    // never remounts the book view or drops its reading position.
    final pageWithStepper = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showStepper)
          BookSearchStepperBar(
            query: query,
            activeIndex: active,
            resultCount: results.length,
            hasMore: hasMore,
            onPrevious: onPrevious,
            onNext: onNext,
            onReopen: onReopen,
            onDismiss: onDismissSearch,
          ),
        Expanded(key: const ValueKey('book_search_page'), child: page),
      ],
    );

    return QuarkReaderPanel(
      isOpen: isOpen,
      page: pageWithStepper,
      title: title,
      onClose: onClose,
      keyPrefix: 'book_search',
      maxHeightFactor: maxHeightFactor,
      child: BookSearchBody(
        query: query,
        results: results,
        hasSearched: hasSearched,
        isLoading: isLoading,
        isLoadingMore: isLoadingMore,
        hasMore: hasMore,
        error: error,
        emptyMessage: emptyMessage,
        activeIndex: active,
        minQueryLength: minQueryLength,
        onQueryChanged: onQueryChanged,
        onQuerySubmitted: onQuerySubmitted,
        onSelect: onSelect,
        onLoadMore: onLoadMore,
        onRetry: onRetry,
      ),
    );
  }
}
