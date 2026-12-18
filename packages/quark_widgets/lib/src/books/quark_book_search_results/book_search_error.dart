import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Error state for `QuarkBookSearchResults`, showing the caller's error
/// sentence and an optional Retry action.
///
/// Key prefixes: `book_search_error` on the message and `book_search_retry` on
/// the Retry button.
class BookSearchError extends StatelessWidget {
  /// Creates an error view displaying [error].
  const BookSearchError({required this.error, this.onRetry, super.key});

  /// User-facing error sentence provided by the caller.
  final String error;

  /// Called when Retry is tapped; null leaves the button out.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final onRetry = this.onRetry;
    return Padding(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingSm,
        children: [
          Text(
            error,
            key: const ValueKey('book_search_error'),
            style: theme.textTheme.bodyMedium?.copyWith(color: tokens.error),
          ),
          if (onRetry != null)
            FilledButton(
              key: const ValueKey('book_search_retry'),
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
        ],
      ),
    );
  }
}
