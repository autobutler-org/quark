import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Compact navigation strip shown above the book page while stepping through
/// search matches without reopening the results panel.
///
/// Tapping the query and counter reopens the search results list; previous and
/// next buttons step through matches; close clears the active search.
///
/// Key prefixes: `book_search_stepper` on the bar, `book_search_reopen` on the
/// reopen button, `book_search_previous` on Previous, `book_search_next` on
/// Next, and `book_search_dismiss` on Close.
class BookSearchStepperBar extends StatelessWidget {
  /// Creates the match-stepping strip.
  const BookSearchStepperBar({
    required this.query,
    required this.activeIndex,
    required this.resultCount,
    required this.hasMore,
    this.onPrevious,
    this.onNext,
    this.onReopen,
    this.onDismiss,
    super.key,
  });

  /// Active search query text.
  final String query;

  /// Zero-based index of the current match.
  final int activeIndex;

  /// Number of matches loaded so far.
  final int resultCount;

  /// Whether additional pages remain beyond [resultCount].
  final bool hasMore;

  /// Called when Previous match is tapped.
  final VoidCallback? onPrevious;

  /// Called when Next match is tapped.
  final VoidCallback? onNext;

  /// Called when the query/count button is tapped to reopen results.
  final VoidCallback? onReopen;

  /// Called when Close is tapped to clear the active search.
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final totalLabel = hasMore ? '$resultCount+' : '$resultCount';
    final position = '${activeIndex + 1} of $totalLabel';
    final trimmed = query.trim();

    return Material(
      key: const ValueKey('book_search_stepper'),
      color: tokens.card,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: tokens.border)),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: const ValueKey('book_search_reopen'),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  onTap: onReopen,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: kMinInteractiveDimension,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tokens.spacingSm,
                      ),
                      child: Row(
                        spacing: tokens.spacingSm,
                        children: [
                          Icon(
                            QuarkIcons.search,
                            size: 18,
                            color: tokens.primary,
                          ),
                          if (trimmed.isNotEmpty)
                            Flexible(
                              child: Text(
                                trimmed,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: tokens.foreground,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          Text(
                            position,
                            maxLines: 1,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: tokens.secondaryForeground,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('book_search_previous'),
                tooltip: 'Previous match',
                icon: const Icon(QuarkIcons.chevron_left),
                color: tokens.secondaryForeground,
                onPressed: onPrevious,
              ),
              IconButton(
                key: const ValueKey('book_search_next'),
                tooltip: 'Next match',
                icon: const Icon(QuarkIcons.chevron_right),
                color: tokens.secondaryForeground,
                onPressed: onNext,
              ),
              IconButton(
                key: const ValueKey('book_search_dismiss'),
                tooltip: 'Clear search',
                icon: const Icon(QuarkIcons.close),
                color: tokens.secondaryForeground,
                onPressed: onDismiss,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
