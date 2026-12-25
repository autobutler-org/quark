import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// The text box and Send button at the bottom of `PhotoCommentsPanel`
/// (#4182). While [isEditing], it holds an existing comment's text and offers
/// Save and Cancel instead.
class PhotoCommentComposer extends StatelessWidget {
  /// Creates the composer around [controller].
  const PhotoCommentComposer({
    required this.controller,
    required this.maxLength,
    required this.onSubmit,
    required this.onCancelEdit,
    this.isEditing = false,
    this.isSending = false,
    super.key,
  });

  /// Holds the text being typed. Owned by the panel.
  final TextEditingController controller;

  /// The longest comment allowed, in characters.
  final int maxLength;

  /// Called when the viewer taps Send or Save.
  final VoidCallback onSubmit;

  /// Called when the viewer taps Cancel while editing.
  final VoidCallback onCancelEdit;

  /// Whether the box holds a comment being changed rather than a new one.
  final bool isEditing;

  /// Whether the comment is on its way to the Quark.
  final bool isSending;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const ValueKey('photo_comment_input'),
          controller: controller,
          enabled: !isSending,
          minLines: 1,
          maxLines: 4,
          maxLength: maxLength,
          maxLengthEnforcement: MaxLengthEnforcement.enforced,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: isEditing ? 'Change your comment' : 'Write a comment',
            border: const OutlineInputBorder(),
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacingSm,
          children: [
            if (isEditing)
              TextButton(
                key: const ValueKey('photo_comment_cancel_edit'),
                onPressed: isSending ? null : onCancelEdit,
                child: const Text('Cancel'),
              ),
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) => FilledButton(
                key: const ValueKey('photo_comment_send'),
                onPressed: isSending || controller.text.trim().isEmpty
                    ? null
                    : onSubmit,
                child: isSending
                    ? const QuarkLoader(size: 18)
                    : Text(isEditing ? 'Save' : 'Send'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
