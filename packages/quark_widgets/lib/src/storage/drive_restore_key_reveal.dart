import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// A dialog that shows a Quark's Backup Key to an admin, once they have
/// typed their password again.
///
/// Until the caller has the words, [words] is null and the dialog asks for
/// the password: [onSubmit] carries it out, [isWorking] disables the form
/// while the Quark answers, and [error] is why it refused. With [words] set
/// it lists them, numbered, with what they are for and where to keep them.
/// The dialog does not close itself: [onClose] fires and the caller pops it.
///
/// Key prefixes: `drive_restore_reveal_password`,
/// `drive_restore_reveal_submit`, `drive_restore_reveal_close`,
/// `drive_restore_reveal_error`, and `drive_restore_reveal_word_<n>` on each
/// word, counted from 1.
///
/// ```dart
/// DriveRestoreKeyReveal(
///   words: null,
///   onSubmit: (password) {},
///   onClose: () {},
/// )
/// ```
class DriveRestoreKeyReveal extends StatefulWidget {
  /// Creates the dialog.
  const DriveRestoreKeyReveal({
    required this.onSubmit,
    required this.onClose,
    this.words,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// The Backup Key's words, in order. Null asks for the password.
  final List<String>? words;

  /// Whether the Quark is being asked for the words.
  final bool isWorking;

  /// Why the Quark refused, in the caller's sentence.
  final String? error;

  /// Called with the password typed.
  final ValueChanged<String> onSubmit;

  /// Called when Cancel or Done is tapped.
  final VoidCallback onClose;

  @override
  State<DriveRestoreKeyReveal> createState() => _DriveRestoreKeyRevealState();
}

class _DriveRestoreKeyRevealState extends State<DriveRestoreKeyReveal> {
  final _password = TextEditingController();

  @override
  void initState() {
    super.initState();
    _password.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.isWorking || _password.text.isEmpty) return;
    widget.onSubmit(_password.text);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final words = widget.words;
    final error = widget.error?.trim();

    return AlertDialog(
      title: const Text('Backup Key'),
      scrollable: true,
      content: words == null
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'The Backup Key is 16 words that open your backup drives '
                  'on a new Quark if this one is lost. Type your password '
                  'to see it.',
                ),
                SizedBox(height: tokens.spacingMd),
                TextField(
                  key: const ValueKey('drive_restore_reveal_password'),
                  controller: _password,
                  enabled: !widget.isWorking,
                  obscureText: true,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Your password',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                if (error != null && error.isNotEmpty) ...[
                  SizedBox(height: tokens.spacingSm),
                  Text(
                    error,
                    key: const ValueKey('drive_restore_reveal_error'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: tokens.error,
                    ),
                  ),
                ],
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Write these words down in order and keep the paper '
                  'somewhere safe, away from the Quark. Anyone who has '
                  'them and a backup drive can read the backup.',
                ),
                SizedBox(height: tokens.spacingMd),
                Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingSm,
                  children: [
                    for (final (index, word) in words.indexed)
                      Container(
                        key: ValueKey('drive_restore_reveal_word_${index + 1}'),
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingSm,
                          vertical: tokens.spacingXs,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(color: tokens.border),
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                        ),
                        child: Text(
                          '${index + 1}. $word',
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                  ],
                ),
              ],
            ),
      actions: [
        TextButton(
          key: const ValueKey('drive_restore_reveal_close'),
          onPressed: widget.isWorking ? null : widget.onClose,
          child: Text(words == null ? 'Cancel' : 'Done'),
        ),
        if (words == null)
          FilledButton(
            key: const ValueKey('drive_restore_reveal_submit'),
            onPressed: widget.isWorking || _password.text.isEmpty
                ? null
                : _submit,
            child: widget.isWorking
                ? const QuarkLoader(size: 20)
                : const Text('Show Backup Key'),
          ),
      ],
    );
  }
}
