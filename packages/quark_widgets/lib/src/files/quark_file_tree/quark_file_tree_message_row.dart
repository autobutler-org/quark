import 'package:material_ui/material_ui.dart';

import '../../models/quark_file_tree_item.dart';
import '../../theme/quark_tokens.dart';
import 'quark_file_tree_row.dart';

/// A `QuarkFileTree` message row beneath an expanded folder: "Empty folder",
/// or the caller's failure text with a Retry button.
///
/// Its text lines up with the names of the folder's children. The Retry
/// button carries `ValueKey('file_tree_retry_<parentId>')`.
class QuarkFileTreeMessageRow extends StatelessWidget {
  /// Creates the row for [message].
  const QuarkFileTreeMessageRow({
    required this.message,
    this.onRetry,
    super.key,
  });

  /// The message to show.
  final QuarkFileTreeMessage message;

  /// Retries loading [QuarkFileTreeMessage.parentId]. Shown only on an error.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    // The chevron column and its gap, so the text sits under the names.
    final start = QuarkFileTreeRow.indentFor(tokens, message.depth) + 24;

    return Padding(
      padding: EdgeInsetsDirectional.only(start: start, end: tokens.spacingSm),
      child: Row(
        children: [
          Expanded(
            child: Text(
              message.message,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: message.isError ? tokens.error : tokens.mutedForeground,
              ),
            ),
          ),
          if (message.isError && onRetry != null)
            TextButton(
              key: ValueKey('file_tree_retry_${message.parentId}'),
              style: TextButton.styleFrom(
                minimumSize: const Size(
                  kMinInteractiveDimension,
                  kMinInteractiveDimension,
                ),
              ),
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
        ],
      ),
    );
  }
}
