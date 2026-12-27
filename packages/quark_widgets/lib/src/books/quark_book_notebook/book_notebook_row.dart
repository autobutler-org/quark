import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/book_notebook_entry.dart';
import '../../theme/quark_reader_palette.dart';
import '../../theme/quark_tokens.dart';
import 'book_notebook_note_editor.dart';

/// One bookmark or highlight row inside `QuarkBookNotebook` (#4871).
///
/// Shows the mark's indicator (a highlight color dot and accent bar, or a
/// bookmark ribbon), its excerpt truncated cleanly to three lines, any note
/// attached to it, an optional `"not found in this edition"` notice when
/// unanchored, and inline edit-note and remove actions.
class BookNotebookRow extends StatelessWidget {
  /// Creates a row for [entry].
  const BookNotebookRow({
    required this.entry,
    required this.isEditing,
    required this.noteController,
    required this.maxNoteLength,
    required this.onSelect,
    required this.onStartEdit,
    required this.onSaveEdit,
    required this.onCancelEdit,
    required this.onRemove,
    super.key,
  });

  /// The mark to render.
  final BookNotebookEntry entry;

  /// Whether this row's inline note editor is currently open.
  final bool isEditing;

  /// Shared text controller for inline note editing.
  final TextEditingController noteController;

  /// Maximum character count accepted in the inline note editor.
  final int maxNoteLength;

  /// Called when the reader taps an anchored row to jump to its location.
  final VoidCallback onSelect;

  /// Called when the reader taps the Edit/Add note button.
  final VoidCallback onStartEdit;

  /// Called when the reader taps Save inside the inline note editor.
  final VoidCallback onSaveEdit;

  /// Called when the reader taps Cancel inside the inline note editor.
  final VoidCallback onCancelEdit;

  /// Called when the reader taps the Remove button.
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final excerpt = entry.excerpt.trim();
    final note = entry.note.trim();
    final highlightColor = entry.color;
    final swatchColor = highlightColor == null
        ? null
        : Color.alphaBlend(
            QuarkReaderPalette.highlightOf(context, highlightColor),
            tokens.background,
          );
    final kindLabel = entry.kind == BookNotebookEntryKind.bookmark
        ? 'Bookmark'
        : '${highlightColor?.label ?? 'Highlight'} highlight';
    final location = entry.locationLabel?.trim();
    final metaLabel = (location != null && location.isNotEmpty)
        ? '$kindLabel · $location'
        : kindLabel;
    final canJump = !entry.isUnanchored && !isEditing;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: Material(
        color: tokens.sidebar,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          side: BorderSide(color: tokens.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('book_notebook_entry_${entry.id}'),
          onTap: canJump ? onSelect : null,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacingSm,
              tokens.spacingXs,
              tokens.spacingXs,
              tokens.spacingSm,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (entry.kind == BookNotebookEntryKind.bookmark)
                      Icon(
                        QuarkIcons.reader_bookmark_filled,
                        size: 16,
                        color: tokens.primary,
                      )
                    else if (swatchColor != null)
                      Semantics(
                        label: kindLabel,
                        child: Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: swatchColor,
                            shape: BoxShape.circle,
                            border: Border.all(color: tokens.outline),
                          ),
                        ),
                      ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Text(
                        metaLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: tokens.mutedForeground,
                        ),
                      ),
                    ),
                    IconButton(
                      key: ValueKey('book_notebook_edit_${entry.id}'),
                      tooltip: entry.hasNote ? 'Edit note' : 'Add note',
                      icon: Icon(
                        entry.hasNote
                            ? QuarkIcons.edit_outlined
                            : QuarkIcons.reader_note,
                      ),
                      iconSize: 18,
                      color: tokens.secondaryForeground,
                      onPressed: isEditing ? null : onStartEdit,
                    ),
                    IconButton(
                      key: ValueKey('book_notebook_remove_${entry.id}'),
                      tooltip: 'Remove',
                      icon: const Icon(QuarkIcons.delete_outline),
                      iconSize: 18,
                      color: tokens.secondaryForeground,
                      onPressed: onRemove,
                    ),
                  ],
                ),
                if (entry.isUnanchored)
                  Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacingXs),
                    child: Row(
                      children: [
                        Icon(
                          QuarkIcons.warning_amber,
                          size: 15,
                          color: tokens.warning,
                        ),
                        SizedBox(width: tokens.spacingXs),
                        Expanded(
                          child: Text(
                            entry.unanchoredLabel!.trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: tokens.warning,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (excerpt.isNotEmpty)
                  Container(
                    padding: swatchColor == null
                        ? EdgeInsets.only(right: tokens.spacingXs)
                        : EdgeInsetsDirectional.fromSTEB(
                            tokens.spacingSm,
                            tokens.spacingXs,
                            tokens.spacingXs,
                            tokens.spacingXs,
                          ),
                    decoration: swatchColor == null
                        ? null
                        : BoxDecoration(
                            border: BorderDirectional(
                              start: BorderSide(color: swatchColor, width: 3),
                            ),
                          ),
                    child: Text(
                      excerpt,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: tokens.foreground,
                      ),
                    ),
                  ),
                if (isEditing)
                  BookNotebookNoteEditor(
                    entryId: entry.id,
                    controller: noteController,
                    maxLength: maxNoteLength,
                    onSave: onSaveEdit,
                    onCancel: onCancelEdit,
                  )
                else if (note.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(
                      top: tokens.spacingXs,
                      right: tokens.spacingXs,
                    ),
                    child: Text(
                      note,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
