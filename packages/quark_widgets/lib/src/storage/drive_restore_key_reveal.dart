import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// A dialog that shows a Quark's Backup Key to an admin, once they have
/// typed their password again, and optionally checks a few sampled words so
/// the admin confirms they wrote the key down (#5393, #6086).
///
/// Until the caller has the words, [words] is null and the dialog asks for
/// the password: [onSubmit] carries it out, [isWorking] disables the form
/// while the Quark answers, and [error] is why it refused. With [words] set
/// it lists them, numbered, with what they are for and where to keep them.
/// When [requireConfirmation] is true, **I wrote it down** ([onContinueToCheck])
/// hides the words and asks for the ones at [checkIndexes] (zero-based) so
/// [onConfirmWords] can check what was typed and pass any mismatch or save
/// failure back as [checkError]; [onBackToWords] shows the words again.
/// The dialog does not close itself: [onClose] fires and the caller pops it.
///
/// Key prefixes: `drive_restore_reveal_password`,
/// `drive_restore_reveal_submit`, `drive_restore_reveal_close`,
/// `drive_restore_reveal_error`, `drive_restore_reveal_word_<n>` on each
/// word (counted from 1), `drive_restore_reveal_continue`,
/// `drive_restore_reveal_check_<n>` on each check field (counted from 1),
/// `drive_restore_reveal_check_error`, `drive_restore_reveal_back`, and
/// `drive_restore_reveal_confirm`.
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
    this.requireConfirmation = false,
    this.confirming = false,
    this.checkIndexes = const [],
    this.checkError,
    this.isSavingConfirmation = false,
    this.closeLabel,
    this.onContinueToCheck,
    this.onBackToWords,
    this.onConfirmWords,
    super.key,
  });

  /// The Backup Key's words, in order. Null asks for the password.
  final List<String>? words;

  /// Whether the Quark is being asked for the words.
  final bool isWorking;

  /// Why the Quark refused, in the caller's sentence.
  final String? error;

  /// Whether the admin must type back sampled words before finishing.
  final bool requireConfirmation;

  /// Whether the dialog is on the sampled-word check step instead of showing
  /// the 16 words.
  final bool confirming;

  /// Zero-based positions in [words] asked for when [confirming] is true.
  final List<int> checkIndexes;

  /// Why the word check or saving confirmation failed, in the caller's words.
  final String? checkError;

  /// Whether the Quark is recording confirmation.
  final bool isSavingConfirmation;

  /// Label for the close / dismiss button. Null uses Cancel before words are
  /// shown, Not now when [requireConfirmation] is true, and Done otherwise.
  final String? closeLabel;

  /// Called with the password typed.
  final ValueChanged<String> onSubmit;

  /// Called when Cancel, Not now, or Done is tapped.
  final VoidCallback onClose;

  /// Called when **I wrote it down** is tapped.
  final VoidCallback? onContinueToCheck;

  /// Called when **Show the words again** is tapped.
  final VoidCallback? onBackToWords;

  /// Called when **Confirm** is tapped, with the typed words in the order of
  /// [checkIndexes], trimmed and lowercased.
  final ValueChanged<List<String>>? onConfirmWords;

  @override
  State<DriveRestoreKeyReveal> createState() => _DriveRestoreKeyRevealState();
}

class _DriveRestoreKeyRevealState extends State<DriveRestoreKeyReveal> {
  final _password = TextEditingController();
  late List<TextEditingController> _typed = _buildCheckControllers();

  List<TextEditingController> _buildCheckControllers() => [
    for (final _ in widget.checkIndexes) TextEditingController(),
  ];

  @override
  void initState() {
    super.initState();
    _password.addListener(() => setState(() {}));
  }

  @override
  void didUpdateWidget(DriveRestoreKeyReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checkIndexes.length != widget.checkIndexes.length ||
        (oldWidget.confirming && !widget.confirming)) {
      for (final controller in _typed) {
        controller.dispose();
      }
      _typed = _buildCheckControllers();
    }
  }

  @override
  void dispose() {
    _password.dispose();
    for (final controller in _typed) {
      controller.dispose();
    }
    super.dispose();
  }

  void _submit() {
    if (widget.isWorking || _password.text.isEmpty) return;
    widget.onSubmit(_password.text);
  }

  void _confirmWords() {
    final onConfirm = widget.onConfirmWords;
    if (widget.isSavingConfirmation || onConfirm == null) return;
    onConfirm([
      for (final controller in _typed) controller.text.trim().toLowerCase(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final words = widget.words;
    final error = widget.error?.trim();
    final checkError = widget.checkError?.trim();
    final busy = widget.isWorking || widget.isSavingConfirmation;
    final inCheckStep =
        words != null && widget.requireConfirmation && widget.confirming;
    final dismissText =
        widget.closeLabel ??
        (widget.requireConfirmation
            ? 'Not now'
            : words == null
            ? 'Cancel'
            : 'Done');

    return AlertDialog(
      title: Text(
        widget.requireConfirmation
            ? 'Write down your Backup Key'
            : 'Backup Key',
      ),
      scrollable: true,
      content: words == null
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.requireConfirmation
                      ? 'If this Quark is ever lost, these words bring '
                            'everything back on a new one. Type your password '
                            'to see them.'
                      : 'The Backup Key is 16 words that open your backup '
                            'drives on a new Quark if this one is lost. Type '
                            'your password to see it.',
                ),
                SizedBox(height: tokens.spacingMd),
                TextField(
                  key: const ValueKey('drive_restore_reveal_password'),
                  controller: _password,
                  enabled: !busy,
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
          : inCheckStep
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'To make sure your paper is right, type these words from it.',
                ),
                SizedBox(height: tokens.spacingMd),
                for (var i = 0; i < widget.checkIndexes.length; i++) ...[
                  if (i > 0) SizedBox(height: tokens.spacingSm),
                  TextField(
                    key: ValueKey(
                      'drive_restore_reveal_check_${widget.checkIndexes[i] + 1}',
                    ),
                    controller: _typed[i],
                    enabled: !busy,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: i == widget.checkIndexes.length - 1
                        ? TextInputAction.done
                        : TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: 'Word ${widget.checkIndexes[i] + 1}',
                      border: const OutlineInputBorder(),
                    ),
                    onSubmitted: i == widget.checkIndexes.length - 1
                        ? (_) => _confirmWords()
                        : null,
                  ),
                ],
                if (checkError != null && checkError.isNotEmpty) ...[
                  SizedBox(height: tokens.spacingSm),
                  Text(
                    checkError,
                    key: const ValueKey('drive_restore_reveal_check_error'),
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
          onPressed: busy ? null : widget.onClose,
          child: Text(dismissText),
        ),
        if (words == null)
          FilledButton(
            key: const ValueKey('drive_restore_reveal_submit'),
            onPressed: busy || _password.text.isEmpty ? null : _submit,
            child: widget.isWorking
                ? const QuarkLoader(size: 20)
                : const Text('Show Backup Key'),
          )
        else if (inCheckStep) ...[
          if (widget.onBackToWords != null)
            TextButton(
              key: const ValueKey('drive_restore_reveal_back'),
              onPressed: busy ? null : widget.onBackToWords,
              child: const Text('Show the words again'),
            ),
          FilledButton(
            key: const ValueKey('drive_restore_reveal_confirm'),
            onPressed: busy || widget.onConfirmWords == null
                ? null
                : _confirmWords,
            child: widget.isSavingConfirmation
                ? const QuarkLoader(size: 20)
                : const Text('Confirm'),
          ),
        ] else if (widget.requireConfirmation)
          FilledButton(
            key: const ValueKey('drive_restore_reveal_continue'),
            onPressed: busy ? null : widget.onContinueToCheck,
            child: const Text('I wrote it down'),
          ),
      ],
    );
  }
}
