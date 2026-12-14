import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/photo_markup.dart';

/// Asks what a markup text box says (#4641): a multi-line field set in the
/// box's own font, Go Regular, and Cancel and Done.
///
/// Each newline starts a line; the box never wraps. As the person types,
/// the field keeps only what a box can hold ([PhotoMarkupMark.cleanText]):
/// a character Go Regular cannot draw, such as an emoji, is dropped, and
/// the text stops at [PhotoMarkupMark.maxTextLines] lines and
/// [PhotoMarkupMark.maxTextRunes] characters, so the Quark draws what the
/// editor shows.
///
/// It does not close itself. [onSubmit] hears the text, and [onCancel]
/// fires on Cancel; the caller pops the dialog. For a new box Done waits for
/// the text to say something. For a box that exists ([initialText] not
/// empty), clearing the field turns Done into Remove, and [onSubmit] hears
/// empty text.
///
/// The typed text is [State] because it is the field's own transient input.
///
/// Key prefixes: `photo_markup_text_field`, `photo_markup_text_cancel` and
/// `photo_markup_text_submit`.
///
/// ```dart
/// final text = await showDialog<String>(
///   context: context,
///   builder: (ctx) => PhotoMarkupTextDialog(
///     onSubmit: (text) => Navigator.of(ctx).pop(text),
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class PhotoMarkupTextDialog extends StatefulWidget {
  /// Creates the dialog.
  const PhotoMarkupTextDialog({
    required this.onSubmit,
    required this.onCancel,
    this.initialText = '',
    super.key,
  });

  /// What the box says now, for a box that exists. Empty for a new box.
  final String initialText;

  /// Called with the text when Done or Remove is tapped. Empty only for a
  /// box that exists, to remove it.
  final ValueChanged<String> onSubmit;

  /// Called when Cancel is tapped.
  final VoidCallback onCancel;

  @override
  State<PhotoMarkupTextDialog> createState() => _PhotoMarkupTextDialogState();
}

class _PhotoMarkupTextDialogState extends State<PhotoMarkupTextDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _isNew => widget.initialText.isEmpty;

  bool get _saysSomething => PhotoMarkupMark.saysSomething(_controller.text);

  @override
  Widget build(BuildContext context) {
    final removes = !_isNew && !_saysSomething;
    return AlertDialog(
      scrollable: true,
      title: Text(_isNew ? 'Add text' : 'Change text'),
      content: SizedBox(
        width: 360,
        child: TextField(
          key: const ValueKey('photo_markup_text_field'),
          controller: _controller,
          autofocus: true,
          minLines: 1,
          maxLines: 6,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          inputFormatters: const [_PhotoMarkupTextFormatter()],
          style: const TextStyle(
            fontFamily: PhotoMarkupMark.fontFamily,
            package: PhotoMarkupMark.fontPackage,
          ),
          decoration: const InputDecoration(
            labelText: 'Text',
            border: OutlineInputBorder(),
          ),
          onChanged: (_) => setState(() {}),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('photo_markup_text_cancel'),
          onPressed: widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('photo_markup_text_submit'),
          onPressed: _saysSomething || removes
              ? () => widget.onSubmit(_saysSomething ? _controller.text : '')
              : null,
          child: Text(removes ? 'Remove' : 'Done'),
        ),
      ],
    );
  }
}

/// Keeps a text box's field to what [PhotoMarkupMark.cleanText] allows.
class _PhotoMarkupTextFormatter extends TextInputFormatter {
  const _PhotoMarkupTextFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final cleaned = PhotoMarkupMark.cleanText(newValue.text);
    if (cleaned == newValue.text) return newValue;
    // A refused character typed is no edit at all.
    if (cleaned == oldValue.text) return oldValue;
    // Pasted text keeps what it can, with the cursor after it.
    final cursor =
        (newValue.selection.end - (newValue.text.length - cleaned.length))
            .clamp(0, cleaned.length);
    return TextEditingValue(
      text: cleaned,
      selection: TextSelection.collapsed(offset: cursor),
    );
  }
}
