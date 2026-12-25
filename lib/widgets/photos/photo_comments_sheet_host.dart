import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_comments_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the comments on one photo of a shared album (#4182): the album item
/// [itemId] of [albumId], titled with the photo's [photoName]. Returns whether
/// anything was sent, changed, deleted or reacted to while it was open, so the
/// caller can refresh the comment counts on its photos.
///
/// A delete asks first. A failed action says so above the comments and leaves
/// what was typed in the box.
Future<bool> showPhotoCommentsSheet(
  BuildContext context, {
  required int albumId,
  required int itemId,
  required String photoName,
  PhotoCommentsController? controller,
}) async {
  final ownedController = controller == null;
  final active =
      controller ?? PhotoCommentsController(albumId: albumId, itemId: itemId);
  final message = ValueNotifier<String?>(null);
  unawaited(active.load());

  await showQuarkSheet<void>(
    context,
    title: 'Comments on $photoName',
    sidePanelOnWide: true,
    builder: (sheetContext) => ListenableBuilder(
      listenable: Listenable.merge([active, message]),
      builder: (sheetContext, _) {
        Future<void> run(Future<Object?> change, String action) async {
          final error = await change;
          if (!sheetContext.mounted) return;
          message.value = error == null ? null : Errors.message(error, action);
        }

        final localizations = MaterialLocalizations.of(sheetContext);
        final loadError = active.error;
        return PhotoCommentsPanel(
          comments: [
            for (final comment in active.comments)
              PhotoCommentEntry(
                id: comment.id,
                author: comment.username,
                text: comment.text,
                timeLabel: photoCommentTimeLabel(
                  comment.createdAt.toLocal(),
                  localizations,
                ),
                edited: comment.editedAt != null,
                canEdit: comment.canEdit,
                canDelete: comment.canDelete,
              ),
          ],
          reactions: active.reactions,
          myReaction: active.myReaction,
          sentCount: active.sentCount,
          busyCommentIds: active.busyCommentIds,
          isLoading: !active.hasLoaded && loadError == null,
          isSending: active.isSending,
          isReacting: active.isReacting,
          error:
              message.value ??
              (loadError == null
                  ? null
                  : Errors.message(loadError, 'load the comments')),
          onSend: (text) => run(active.send(text), 'send your comment'),
          onEdit: (comment, text) =>
              run(active.edit(comment.id, text), 'change your comment'),
          onDelete: (comment) async {
            final confirmed = await showDialog<bool>(
              context: sheetContext,
              builder: (dialogContext) => ConfirmDeleteDialog(
                title: 'Delete this comment?',
                body:
                    'The comment is removed for everyone in this album. '
                    'This cannot be undone.',
                keyPrefix: 'photo_comment_delete',
                confirmLabel: 'Delete',
                onConfirm: () => Navigator.of(dialogContext).pop(true),
                onCancel: () => Navigator.of(dialogContext).pop(false),
              ),
            );
            if (confirmed != true) return;
            await run(active.delete(comment.id), 'delete the comment');
          },
          onReact: (kind) => run(active.react(kind), 'save your reaction'),
        );
      },
    ),
  );

  final changed = active.changed;
  message.dispose();
  if (ownedController) active.dispose();
  return changed;
}

/// When a comment was written, for the line under its author: the date and
/// the time of day, as [localizations] writes them.
String photoCommentTimeLabel(
  DateTime at,
  MaterialLocalizations localizations,
) =>
    '${localizations.formatMediumDate(at)}, '
    '${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(at))}';
