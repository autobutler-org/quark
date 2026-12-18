import 'package:material_ui/material_ui.dart';

import '../models/book_highlight_color.dart';
import '../theme/quark_reader_palette.dart';
import '../theme/quark_tokens.dart';

/// Dialog for adding or editing a note on a highlighted passage in a book
/// (#4870).
///
/// Shows the passage's [excerpt] beside a color bar matching [highlightColor],
/// a multiline text field pre-filled with [initialNote], and Cancel / Save
/// buttons. It does not pop itself; the caller handles [onSave] and [onCancel].
///
/// Key prefixes: `book_note_field`, `book_note_cancel`, and `book_note_save`.
///
/// ```dart
/// showDialog<String>(
///   context: context,
///   builder: (dialogContext) => QuarkBookNoteDialog(
///     excerpt: selection.text,
///     highlightColor: BookHighlightColor.yellow,
///     onSave: (note) => Navigator.of(dialogContext).pop(note),
///     onCancel: () => Navigator.of(dialogContext).pop(),
///   ),
/// );
/// ```
class QuarkBookNoteDialog extends StatefulWidget {
  /// Creates a note editor dialog for [excerpt].
  const QuarkBookNoteDialog({
    required this.excerpt,
    required this.onSave,
    required this.onCancel,
    this.initialNote = '',
    this.highlightColor = BookHighlightColor.yellow,
    this.maxLength = 10000,
    super.key,
  });

  /// Quoted passage the note belongs to; omitted when empty.
  final String excerpt;

  /// Existing note text to edit, or empty for a new note.
  final String initialNote;

  /// Highlight color shown on the excerpt accent bar.
  final BookHighlightColor highlightColor;

  /// Maximum characters accepted in the note field.
  final int maxLength;

  /// Called with the trimmed note text when Save is tapped.
  final ValueChanged<String> onSave;

  /// Called when Cancel is tapped.
  final VoidCallback onCancel;

  @override
  State<QuarkBookNoteDialog> createState() => _QuarkBookNoteDialogState();
}

class _QuarkBookNoteDialogState extends State<QuarkBookNoteDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialNote,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() => widget.onSave(_controller.text.trim());

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final excerpt = widget.excerpt.trim();
    final barColor = Color.alphaBlend(
      QuarkReaderPalette.highlightOf(context, widget.highlightColor),
      tokens.background,
    );

    return AlertDialog(
      title: Text(widget.initialNote.trim().isEmpty ? 'Add note' : 'Edit note'),
      content: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (excerpt.isNotEmpty) ...[
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: tokens.spacingSm,
                    vertical: tokens.spacingXs,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.sidebar,
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                    border: Border(left: BorderSide(color: barColor, width: 4)),
                  ),
                  child: Text(
                    excerpt,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      color: tokens.secondaryForeground,
                    ),
                  ),
                ),
                SizedBox(height: tokens.spacingMd),
              ],
              TextField(
                key: const ValueKey('book_note_field'),
                controller: _controller,
                autofocus: true,
                minLines: 3,
                maxLines: 6,
                maxLength: widget.maxLength,
                textInputAction: TextInputAction.newline,
                decoration: const InputDecoration(
                  labelText: 'Note',
                  hintText: 'Write a note…',
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('book_note_cancel'),
          onPressed: widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('book_note_save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
