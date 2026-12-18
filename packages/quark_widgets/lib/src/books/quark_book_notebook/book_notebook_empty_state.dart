import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Empty-state message inside `QuarkBookNotebook` (#4871).
class BookNotebookEmptyState extends StatelessWidget {
  /// Creates an empty state displaying [message].
  const BookNotebookEmptyState({required this.message, super.key});

  /// Plain message shown when no marks match.
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Text(
          message,
          key: const ValueKey('book_notebook_empty'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: tokens.secondaryForeground,
          ),
        ),
      ),
    );
  }
}
