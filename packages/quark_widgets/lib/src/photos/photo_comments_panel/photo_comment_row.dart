import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../models/photo_comment_item.dart';
import '../../theme/quark_tokens.dart';

/// One comment in `PhotoCommentsPanel` (#4182): who wrote it, when, the text,
/// and labeled Edit and Delete buttons when the viewer may use them.
class PhotoCommentRow extends StatelessWidget {
  /// Creates a row for [comment].
  const PhotoCommentRow({
    required this.comment,
    required this.onEdit,
    required this.onDelete,
    this.isBusy = false,
    this.isEditing = false,
    super.key,
  });

  /// The comment to show.
  final PhotoCommentEntry comment;

  /// Called when the viewer taps Edit.
  final VoidCallback onEdit;

  /// Called when the viewer taps Delete.
  final VoidCallback onDelete;

  /// Whether a change to this comment is being saved.
  final bool isBusy;

  /// Whether this comment's text is in the composer being edited.
  final bool isEditing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );
    final buttonStyle = TextButton.styleFrom(
      minimumSize: const Size(
        kMinInteractiveDimension,
        kMinInteractiveDimension,
      ),
    );
    return Container(
      key: ValueKey('photo_comment_${comment.id}'),
      margin: EdgeInsets.only(bottom: tokens.spacingSm),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: isEditing
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: tokens.spacingSm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                comment.author,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                comment.edited
                    ? '${comment.timeLabel} · edited'
                    : comment.timeLabel,
                style: muted,
              ),
            ],
          ),
          SizedBox(height: tokens.spacingXs),
          SelectableText(comment.text, style: theme.textTheme.bodyLarge),
          if (isBusy)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacingXs),
              child: const Align(
                alignment: Alignment.centerLeft,
                child: QuarkLoader(size: 18),
              ),
            )
          else if (comment.canEdit || comment.canDelete)
            Wrap(
              spacing: tokens.spacingXs,
              children: [
                if (comment.canEdit)
                  TextButton(
                    key: ValueKey('photo_comment_edit_${comment.id}'),
                    style: buttonStyle,
                    onPressed: onEdit,
                    child: const Text('Edit'),
                  ),
                if (comment.canDelete)
                  TextButton(
                    key: ValueKey('photo_comment_delete_${comment.id}'),
                    style: buttonStyle.copyWith(
                      foregroundColor: WidgetStatePropertyAll(tokens.error),
                    ),
                    onPressed: onDelete,
                    child: const Text('Delete'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
