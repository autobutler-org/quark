import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// A dialog for typing, pasting or fixing one song's lyrics.
///
/// The text field starts with [initialText], one lyric line per line. **Save**
/// calls [onSave] with the text as it stands and is off while the field is
/// blank, unchanged, or [isSaving]. **Remove lyrics** shows only when
/// [onRemove] is given, and the caller confirms before removing anything.
/// [hasTiming] adds a note that the bracketed times at the start of each line
/// keep the lyrics in step with the song. The dialog never closes itself: the
/// caller pops it from [onCancel] or once a save lands, and passes its own
/// sentence as [error] when one fails.
///
/// Keys: `music_lyrics_editor_dialog` on the dialog, `music_lyrics_editor_text`
/// on the field, `music_lyrics_editor_save`, `music_lyrics_editor_cancel` and
/// `music_lyrics_editor_remove` on the buttons, and `music_lyrics_editor_error`
/// on [error].
///
/// ```dart
/// MusicLyricsEditorDialog(
///   title: 'Edit lyrics',
///   subtitle: track.title,
///   initialText: lyrics.editText,
///   hasTiming: lyrics.synced,
///   isSaving: lyrics.isSaving,
///   error: lyrics.saveError,
///   onSave: save,
///   onRemove: lyrics.canRemove ? remove : null,
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class MusicLyricsEditorDialog extends StatefulWidget {
  /// Creates the editor starting with [initialText].
  const MusicLyricsEditorDialog({
    required this.onSave,
    required this.onCancel,
    this.title = 'Edit lyrics',
    this.subtitle,
    this.initialText = '',
    this.hasTiming = false,
    this.isSaving = false,
    this.error,
    this.onRemove,
    super.key,
  });

  /// The dialog's heading, such as `Add lyrics` or `Edit lyrics`.
  final String title;

  /// A line under [title] naming the song, or null.
  final String? subtitle;

  /// The lyrics the field starts with, one line per line.
  final String initialText;

  /// Whether [initialText] carries a bracketed time before each line, which
  /// adds the note explaining them.
  final bool hasTiming;

  /// Whether a save or removal is running, which turns the buttons off.
  final bool isSaving;

  /// Why the last save or removal failed, written by the caller, or null.
  final String? error;

  /// Called with the field's text when the person taps **Save**.
  final ValueChanged<String> onSave;

  /// Called when the person taps **Cancel**.
  final VoidCallback onCancel;

  /// Called when the person taps **Remove lyrics**. Null hides the button.
  final VoidCallback? onRemove;

  @override
  State<MusicLyricsEditorDialog> createState() =>
      _MusicLyricsEditorDialogState();
}

class _MusicLyricsEditorDialogState extends State<MusicLyricsEditorDialog> {
  late final TextEditingController _text = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final subtitle = widget.subtitle;
    final error = widget.error;
    final onRemove = widget.onRemove;
    return AlertDialog(
      key: const ValueKey('music_lyrics_editor_dialog'),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.title),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            SizedBox(height: tokens.spacingXs),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
          ],
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('music_lyrics_editor_text'),
                controller: _text,
                enabled: !widget.isSaving,
                autofocus: true,
                minLines: 8,
                maxLines: 14,
                keyboardType: TextInputType.multiline,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Lyrics',
                  hintText: 'Type or paste the words, one line at a time',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              if (widget.hasTiming) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  'The times in brackets keep each line in step with the '
                  'song. Leave them as they are to keep the timing.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              ],
              if (error != null) ...[
                SizedBox(height: tokens.spacingSm),
                Text(
                  error,
                  key: const ValueKey('music_lyrics_editor_error'),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actionsOverflowButtonSpacing: tokens.spacingXs,
      actions: [
        if (onRemove != null)
          TextButton(
            key: const ValueKey('music_lyrics_editor_remove'),
            onPressed: widget.isSaving ? null : onRemove,
            style: TextButton.styleFrom(
              foregroundColor: theme.colorScheme.error,
            ),
            child: const Text('Remove lyrics'),
          ),
        TextButton(
          key: const ValueKey('music_lyrics_editor_cancel'),
          onPressed: widget.isSaving ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        // Rebuilds with the field, so Save follows what is typed.
        ListenableBuilder(
          listenable: _text,
          builder: (context, _) {
            final text = _text.text;
            final canSave =
                !widget.isSaving &&
                text.trim().isNotEmpty &&
                text != widget.initialText;
            return FilledButton(
              key: const ValueKey('music_lyrics_editor_save'),
              onPressed: canSave ? () => widget.onSave(text) : null,
              child: widget.isSaving
                  ? const QuarkLoader(size: 20)
                  : const Text('Save'),
            );
          },
        ),
      ],
    );
  }
}
