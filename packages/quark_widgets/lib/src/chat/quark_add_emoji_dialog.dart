import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';
import 'chat_emoji.dart';
import 'chat_household_emoji_image.dart';

/// Asks for the picture and the name of a new household emoji (#5366), and
/// says that the Quark can see both.
///
/// [onPickImage] fires when a picture is wanted; the caller picks one and
/// hands it back as [image], which is then shown as small as it is in a
/// message. The name is put in lowercase as it is typed, with a dash for each
/// space, and [validator] says why one can't be used. [onSubmit] gets the name
/// once there is a picture and a name to use.
///
/// It does not close itself: the caller that pushed the dialog pops it, on
/// [onCancel] or once the Quark has taken the emoji. While that request is out
/// the caller passes [isSubmitting], and a refusal comes back in as [error].
///
/// The typed name is [State] because it is the form's own transient input,
/// thrown away when the dialog closes.
///
/// Key prefixes: `add_emoji_pick`, `add_emoji_name`, `add_emoji_cancel` and
/// `add_emoji_submit`.
///
/// ```dart
/// QuarkAddEmojiDialog(
///   image: picked == null ? null : MemoryImage(picked),
///   onPickImage: pick,
///   validator: (name) => taken.contains(name) ? takenText : null,
///   onSubmit: add,
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class QuarkAddEmojiDialog extends StatefulWidget {
  /// Creates the dialog.
  const QuarkAddEmojiDialog({
    required this.onPickImage,
    required this.onSubmit,
    required this.onCancel,
    this.image,
    this.validator,
    this.isSubmitting = false,
    this.error,
    super.key,
  });

  /// Called when the picture button is tapped, to pick one or another.
  final VoidCallback onPickImage;

  /// Called with the name when "Add" is tapped or the keyboard's done key is
  /// pressed. Never called without [image], or with a name [validator]
  /// refuses.
  final ValueChanged<String> onSubmit;

  /// Called when "Cancel" is tapped.
  final VoidCallback onCancel;

  /// The picture picked so far, or null.
  final ImageProvider? image;

  /// Why the name cannot be used, or null when it can. Called on every edit,
  /// never with an empty name. Its sentence is composed by the caller and
  /// shown in place of [error].
  final String? Function(String name)? validator;

  /// Whether the emoji is being added. Turns every button off.
  final bool isSubmitting;

  /// A sentence saying why the last attempt was refused, composed by the
  /// caller.
  final String? error;

  /// What the dialog says about who sees the emoji.
  static const String privacyText =
      'Your Quark can see the picture and its name, and so can everyone who '
      'uses Chat on it. It can\'t see which messages use it.';

  @override
  State<QuarkAddEmojiDialog> createState() => _QuarkAddEmojiDialogState();
}

class _QuarkAddEmojiDialogState extends State<QuarkAddEmojiDialog> {
  final _controller = TextEditingController();

  static final _lowercase = TextInputFormatter.withFunction(
    (_, value) => value.copyWith(
      text: value.text.toLowerCase().replaceAll(RegExp(r'\s'), '-'),
    ),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _name => _controller.text;

  String? get _problem => _name.isEmpty ? null : widget.validator?.call(_name);

  bool get _canSubmit =>
      !widget.isSubmitting &&
      widget.image != null &&
      _name.isNotEmpty &&
      _problem == null;

  void _submit() {
    if (_canSubmit) widget.onSubmit(_name);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final image = widget.image;
    final error = _problem ?? widget.error;
    final muted = TextStyle(color: tokens.mutedForeground);

    return AlertDialog(
      // The keyboard, or a long refusal, scrolls it on a small phone.
      scrollable: true,
      title: const Text('Add emoji'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacingMd,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('add_emoji_pick'),
              onPressed: widget.isSubmitting ? null : widget.onPickImage,
              icon: const Icon(QuarkIcons.image_outlined),
              label: Text(
                image == null ? 'Choose a picture' : 'Choose another picture',
              ),
            ),
            if (image != null)
              Text.rich(
                TextSpan(
                  style: TextStyle(color: tokens.foreground),
                  children: [
                    const TextSpan(text: 'In a message: good morning '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: ChatHouseholdEmojiImage(
                        name: _name.isEmpty ? 'emoji' : _name,
                        image: image,
                        size: 18,
                      ),
                    ),
                  ],
                ),
              ),
            TextField(
              key: const ValueKey('add_emoji_name'),
              controller: _controller,
              maxLength: ChatEmojis.maxHouseholdNameLength,
              autocorrect: false,
              inputFormatters: [_lowercase],
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'our-dog',
                border: OutlineInputBorder(),
              ),
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
            ),
            if (error != null)
              Text(error, style: TextStyle(color: tokens.error)),
            Text(QuarkAddEmojiDialog.privacyText, style: muted),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('add_emoji_cancel'),
          onPressed: widget.isSubmitting ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('add_emoji_submit'),
          onPressed: _canSubmit ? _submit : null,
          child: widget.isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Add'),
        ),
      ],
    );
  }
}
