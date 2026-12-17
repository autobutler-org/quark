import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Inline note editor shown inside a `BookNotebookRow` when editing a note in
/// place (#4871).
class BookNotebookNoteEditor extends StatelessWidget {
  /// Creates an inline note editor for entry [entryId].
  const BookNotebookNoteEditor({
    required this.entryId,
    required this.controller,
    required this.maxLength,
    required this.onSave,
    required this.onCancel,
    super.key,
  });

  /// Identifier of the entry being edited, used for deterministic keys.
  final String entryId;

  /// Shared text controller owned by `BookNotebookBody`.
  final TextEditingController controller;

  /// Maximum character count accepted in the note field.
  final int maxLength;

  /// Called when the reader taps Save.
  final VoidCallback onSave;

  /// Called when the reader taps Cancel.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingSm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: ValueKey('book_notebook_note_field_$entryId'),
            controller: controller,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            maxLength: maxLength,
            textInputAction: TextInputAction.newline,
            decoration: const InputDecoration(
              labelText: 'Note',
              hintText: 'Write a note…',
              alignLabelWithHint: true,
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                key: ValueKey('book_notebook_note_cancel_$entryId'),
                onPressed: onCancel,
                child: const Text('Cancel'),
              ),
              SizedBox(width: tokens.spacingXs),
              FilledButton(
                key: ValueKey('book_notebook_note_save_$entryId'),
                onPressed: onSave,
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
