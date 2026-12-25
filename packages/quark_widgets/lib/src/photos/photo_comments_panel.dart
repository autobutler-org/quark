import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_comment_item.dart';
import '../theme/quark_tokens.dart';
import 'photo_comments_panel/photo_comment_composer.dart';
import 'photo_comments_panel/photo_comment_row.dart';
import 'photo_comments_panel/photo_reaction_bar.dart';

/// Everything said about one photo in a shared album (#4182): a row of four
/// large reaction buttons, the comments oldest first, and a box to write one.
/// Written for people who are not at home with computers: every action is a
/// labeled button, nothing hides behind a long press, and the only choices
/// are the ones on screen.
///
/// Holds no domain state: [comments], [reactions], [myReaction], [isLoading],
/// [isSending], [busyCommentIds] and [error] flow in, and [onSend], [onEdit],
/// [onDelete] and [onReact] flow out. It keeps only the text being typed and
/// which comment that text is an edit of. When [sentCount] goes up the box is
/// cleared, so a comment that failed to send stays in the box to try again.
///
/// Key prefixes: `photo_reaction_<kind>` on each reaction button (`heart`,
/// `thumbs_up`, `smile`, `surprised`), `photo_comments_empty` when nobody has
/// commented, `photo_comment_<id>` on each comment with
/// `photo_comment_edit_<id>` and `photo_comment_delete_<id>` on its buttons,
/// `photo_comment_input` on the text box, `photo_comment_send` on Send (Save
/// while editing) and `photo_comment_cancel_edit` on Cancel.
///
/// ```dart
/// PhotoCommentsPanel(
///   comments: controller.comments,
///   reactions: controller.reactions,
///   myReaction: controller.myReaction,
///   sentCount: controller.sentCount,
///   onSend: controller.send,
///   onEdit: (comment, text) => controller.edit(comment.id, text),
///   onDelete: (comment) => controller.delete(comment.id),
///   onReact: controller.react,
/// );
/// ```
class PhotoCommentsPanel extends StatefulWidget {
  /// Creates the comments panel.
  const PhotoCommentsPanel({
    required this.comments,
    required this.reactions,
    required this.onSend,
    required this.onEdit,
    required this.onDelete,
    required this.onReact,
    this.myReaction,
    this.sentCount = 0,
    this.maxLength = 500,
    this.busyCommentIds = const {},
    this.isLoading = false,
    this.isSending = false,
    this.isReacting = false,
    this.error,
    super.key,
  });

  /// The photo's comments, oldest first.
  final List<PhotoCommentEntry> comments;

  /// Everyone's reactions to the photo.
  final List<PhotoReactionEntry> reactions;

  /// Called with the text of a new comment when the viewer taps Send.
  final ValueChanged<String> onSend;

  /// Called with a comment and its new text when the viewer saves an edit.
  final void Function(PhotoCommentEntry comment, String text) onEdit;

  /// Called when the viewer taps Delete on a comment. The caller confirms.
  final ValueChanged<PhotoCommentEntry> onDelete;

  /// Called with the reaction the viewer chose, or null to take theirs back.
  final ValueChanged<PhotoReactionKind?> onReact;

  /// The viewer's own reaction, or null for none.
  final PhotoReactionKind? myReaction;

  /// How many comments or edits the caller has saved. The text box clears
  /// each time it goes up.
  final int sentCount;

  /// The longest comment allowed, in characters.
  final int maxLength;

  /// IDs of comments with an edit or delete in flight.
  final Set<int> busyCommentIds;

  /// Whether the comments are loading. Shows a `QuarkLoader`.
  final bool isLoading;

  /// Whether a new comment or an edit is being saved.
  final bool isSending;

  /// Whether a reaction is being saved.
  final bool isReacting;

  /// A user-facing error message composed by the app, or null.
  final String? error;

  @override
  State<PhotoCommentsPanel> createState() => _PhotoCommentsPanelState();
}

class _PhotoCommentsPanelState extends State<PhotoCommentsPanel> {
  final _text = TextEditingController();
  PhotoCommentEntry? _editing;

  @override
  void didUpdateWidget(PhotoCommentsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sentCount != oldWidget.sentCount) _reset();
    final editing = _editing;
    if (editing != null &&
        !widget.comments.any((comment) => comment.id == editing.id)) {
      _reset();
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _reset() {
    _editing = null;
    _text.clear();
  }

  void _submit() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    final editing = _editing;
    if (editing == null) {
      widget.onSend(text);
    } else {
      widget.onEdit(editing, text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final editing = _editing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (error != null) ...[
          Text(error, style: TextStyle(color: tokens.error)),
          SizedBox(height: tokens.spacingSm),
        ],
        if (widget.isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else ...[
          PhotoReactionBar(
            reactions: widget.reactions,
            myReaction: widget.myReaction,
            enabled: !widget.isReacting,
            onReact: widget.onReact,
          ),
          SizedBox(height: tokens.spacingMd),
          Text(
            'Comments',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          if (widget.comments.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
              child: Text(
                'No comments yet. Be the first to say something.',
                key: const ValueKey('photo_comments_empty'),
                style: TextStyle(color: tokens.mutedForeground),
              ),
            )
          else
            for (final comment in widget.comments)
              PhotoCommentRow(
                comment: comment,
                isBusy: widget.busyCommentIds.contains(comment.id),
                isEditing: editing?.id == comment.id,
                onEdit: () => setState(() {
                  _editing = comment;
                  _text.text = comment.text;
                }),
                onDelete: () => widget.onDelete(comment),
              ),
          SizedBox(height: tokens.spacingSm),
          PhotoCommentComposer(
            controller: _text,
            maxLength: widget.maxLength,
            isEditing: editing != null,
            isSending: widget.isSending,
            onSubmit: _submit,
            onCancelEdit: () => setState(_reset),
          ),
        ],
      ],
    );
  }
}
