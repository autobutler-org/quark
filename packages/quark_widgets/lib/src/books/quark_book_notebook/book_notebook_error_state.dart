import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Error state with an optional Retry button inside `QuarkBookNotebook` (#4871).
class BookNotebookErrorState extends StatelessWidget {
  /// Creates an error state rendering the caller's [message].
  const BookNotebookErrorState({
    required this.message,
    this.onRetry,
    super.key,
  });

  /// User-facing error text composed by the caller.
  final String message;

  /// Called when Retry is tapped; null omits the button.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.error,
                ),
              ),
            ),
            if (onRetry != null) ...[
              SizedBox(height: tokens.spacingMd),
              OutlinedButton(
                key: const ValueKey('book_notebook_retry'),
                onPressed: onRetry,
                child: const Text('Retry'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
