import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../models/book_search_hit.dart';
import '../../theme/quark_tokens.dart';
import 'book_search_error.dart';
import 'book_search_field.dart';
import 'book_search_result_list.dart';

/// The inside of `QuarkBookSearchResults`: the search field, match count, and
/// loading, error, empty, or grouped result states.
///
/// Stateful only for the Flutter-owned [TextEditingController], [FocusNode],
/// and [ScrollController].
class BookSearchBody extends StatefulWidget {
  /// Creates the search panel body.
  const BookSearchBody({
    required this.query,
    required this.results,
    required this.onQueryChanged,
    required this.onSelect,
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
    super.key,
  });

  /// Current search query text.
  final String query;

  /// Loaded search matches in reading order.
  final List<BookSearchHit> results;

  /// Called as the user edits or clears the query.
  final ValueChanged<String> onQueryChanged;

  /// Called with the tapped match's index in [results].
  final ValueChanged<int> onSelect;

  /// Whether a search has completed for the current query.
  final bool hasSearched;

  /// Whether the initial page of results is loading.
  final bool isLoading;

  /// Whether an additional page of results is loading.
  final bool isLoadingMore;

  /// Whether more result pages remain on the server.
  final bool hasMore;

  /// Caller-formatted error sentence, or null.
  final String? error;

  /// Message shown when [hasSearched] is true and [results] is empty.
  final String emptyMessage;

  /// Index of the currently active match, or null.
  final int? activeIndex;

  /// Minimum non-whitespace character count before searching.
  final int minQueryLength;

  /// Called when the user submits from the keyboard.
  final ValueChanged<String>? onQuerySubmitted;

  /// Called when the list scrolls near the bottom and more pages exist.
  final VoidCallback? onLoadMore;

  /// Called when Retry is tapped after an error.
  final VoidCallback? onRetry;

  @override
  State<BookSearchBody> createState() => _BookSearchBodyState();
}

class _BookSearchBodyState extends State<BookSearchBody> {
  late final TextEditingController _textController = TextEditingController(
    text: widget.query,
  );
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  @override
  void didUpdateWidget(BookSearchBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != _textController.text) {
      _textController.value = TextEditingValue(
        text: widget.query,
        selection: TextSelection.collapsed(offset: widget.query.length),
      );
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _handleClear() {
    _textController.clear();
    widget.onQueryChanged('');
    _focusNode.requestFocus();
  }

  String _countLabel() {
    final count = widget.results.length;
    if (widget.hasMore) return '$count+ matches';
    return count == 1 ? '1 match' : '$count matches';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final trimmed = widget.query.trim();
    final tooShort =
        trimmed.isNotEmpty && trimmed.runes.length < widget.minQueryLength;

    final Widget content;
    if (widget.isLoading && widget.results.isEmpty) {
      content = const Center(child: QuarkLoader());
    } else if (widget.error != null && widget.results.isEmpty) {
      content = SingleChildScrollView(
        child: BookSearchError(error: widget.error!, onRetry: widget.onRetry),
      );
    } else if (widget.results.isNotEmpty) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacingMd,
              0,
              tokens.spacingMd,
              tokens.spacingSm,
            ),
            child: Text(
              _countLabel(),
              key: const ValueKey('book_search_count'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
          ),
          Expanded(
            child: BookSearchResultList(
              results: widget.results,
              scrollController: _scrollController,
              activeIndex: widget.activeIndex,
              hasMore: widget.hasMore,
              isLoadingMore: widget.isLoadingMore,
              loadMoreError: widget.error,
              onSelect: widget.onSelect,
              onLoadMore: widget.onLoadMore,
              onRetry: widget.onRetry,
            ),
          ),
        ],
      );
    } else if (widget.hasSearched) {
      content = SingleChildScrollView(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Text(
          widget.emptyMessage,
          key: const ValueKey('book_search_empty'),
          style: theme.textTheme.bodyLarge?.copyWith(
            color: tokens.secondaryForeground,
          ),
        ),
      );
    } else if (tooShort) {
      content = SingleChildScrollView(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Text(
          'Type at least ${widget.minQueryLength} characters to search.',
          key: const ValueKey('book_search_hint'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: tokens.mutedForeground,
          ),
        ),
      );
    } else {
      content = const SizedBox.shrink();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BookSearchField(
          controller: _textController,
          focusNode: _focusNode,
          hasText: widget.query.isNotEmpty,
          autofocus: widget.query.isEmpty,
          onChanged: widget.onQueryChanged,
          onSubmitted: widget.onQuerySubmitted,
          onClear: _handleClear,
        ),
        Flexible(child: content),
      ],
    );
  }
}
