import 'package:material_ui/material_ui.dart';

import '../../models/book_search_hit.dart';
import '../../theme/quark_tokens.dart';

/// One search result row in `QuarkBookSearchResults`: a snippet with the
/// matched word or phrase rendered in bold.
class BookSearchResultRow extends StatelessWidget {
  /// Creates a tappable result row for [hit].
  const BookSearchResultRow({
    required this.hit,
    required this.isActive,
    required this.onTap,
    super.key,
  });

  /// The minimum tap height, meeting the 48dp touch target guideline.
  static const double minHeight = 48;

  /// The search hit whose snippet is rendered.
  final BookSearchHit hit;

  /// Whether this hit is currently active on the page.
  final bool isActive;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final baseStyle = theme.textTheme.bodyMedium?.copyWith(
      color: tokens.secondaryForeground,
    );
    final matchStyle = baseStyle?.copyWith(
      color: tokens.foreground,
      fontWeight: FontWeight.w700,
    );
    final snippet = hit.snippet;
    final start = BookSearchHit.utf16OffsetForRune(snippet, hit.matchStart);
    final end = BookSearchHit.utf16OffsetForRune(
      snippet,
      hit.matchEnd,
    ).clamp(start, snippet.length);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: isActive ? tokens.primary.withValues(alpha: 0.12) : null,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingSm + tokens.spacingXs,
            ),
            child: Text.rich(
              TextSpan(
                style: baseStyle,
                children: [
                  if (start > 0) TextSpan(text: snippet.substring(0, start)),
                  if (end > start)
                    TextSpan(
                      text: snippet.substring(start, end),
                      style: matchStyle,
                    ),
                  if (end < snippet.length)
                    TextSpan(text: snippet.substring(end)),
                ],
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}
