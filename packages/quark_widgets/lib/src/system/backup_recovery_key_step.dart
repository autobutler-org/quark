import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// The step of off-site backup setup that hands the household its Backup
/// Recovery Key: the words, numbered, with the rule for keeping them, and
/// then a check that they were written down.
///
/// It has two faces. With [confirming] false it shows every one of [words]
/// and **I wrote it down** ([onContinue]). With [confirming] true the words
/// are gone and it asks for the ones at [checkIndexes] (zero-based);
/// **Finish** calls [onConfirm] with what was typed, in the order of
/// [checkIndexes], trimmed and lowercased. The caller compares them and
/// passes what is wrong as [error]. [onBack] shows the words again.
///
/// Key prefixes: `backup_recovery_key_word_<n>` on each numbered word (from
/// 1), `backup_recovery_key_continue` on I wrote it down,
/// `backup_recovery_key_check_<n>` on each check field (the word's number),
/// `backup_recovery_key_error` on the error line, `backup_recovery_key_back`
/// on Show the words again, and `backup_recovery_key_confirm` on Finish.
///
/// ```dart
/// BackupRecoveryKeyStep(
///   words: key,
///   confirming: confirming,
///   checkIndexes: const [2, 7, 13],
///   error: mismatch,
///   onContinue: () => setState(() => confirming = true),
///   onBack: () => setState(() => confirming = false),
///   onConfirm: check,
/// )
/// ```
class BackupRecoveryKeyStep extends StatefulWidget {
  /// Creates the step for [words].
  const BackupRecoveryKeyStep({
    required this.words,
    required this.checkIndexes,
    required this.onContinue,
    required this.onConfirm,
    this.confirming = false,
    this.isSubmitting = false,
    this.error,
    this.onBack,
    super.key,
  });

  /// The key's words, in order.
  final List<String> words;

  /// The zero-based positions in [words] asked for while [confirming].
  final List<int> checkIndexes;

  /// Whether the step is asking the words back instead of showing them.
  final bool confirming;

  /// Whether the caller is saving. Disables the step.
  final bool isSubmitting;

  /// What went wrong, in the caller's words. Null draws no line.
  final String? error;

  /// Called when I wrote it down is tapped.
  final VoidCallback onContinue;

  /// Called when Finish is tapped, with the typed words in the order of
  /// [checkIndexes].
  final ValueChanged<List<String>> onConfirm;

  /// Called when Show the words again is tapped. Null draws no button.
  final VoidCallback? onBack;

  @override
  State<BackupRecoveryKeyStep> createState() => _BackupRecoveryKeyStepState();
}

class _BackupRecoveryKeyStepState extends State<BackupRecoveryKeyStep> {
  late List<TextEditingController> _typed = _controllers();

  List<TextEditingController> _controllers() => [
    for (final _ in widget.checkIndexes) TextEditingController(),
  ];

  @override
  void didUpdateWidget(BackupRecoveryKeyStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checkIndexes.length != widget.checkIndexes.length) {
      for (final controller in _typed) {
        controller.dispose();
      }
      _typed = _controllers();
    }
  }

  @override
  void dispose() {
    for (final controller in _typed) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final body = theme.textTheme.bodyMedium?.copyWith(
      color: tokens.cardForeground,
    );
    final busy = widget.isSubmitting;
    final error = widget.error;
    final onBack = widget.onBack;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        if (!widget.confirming) ...[
          Text(
            'This is your Backup Recovery Key. If your Quark is ever lost, '
            'stolen or destroyed, these ${widget.words.length} words are the '
            'only way to open the copy kept away from home.',
            style: body,
          ),
          Wrap(
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              for (var i = 0; i < widget.words.length; i++)
                DecoratedBox(
                  key: ValueKey('backup_recovery_key_word_${i + 1}'),
                  decoration: BoxDecoration(
                    color: tokens.background,
                    border: Border.all(color: tokens.border),
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spacingSm,
                      vertical: tokens.spacingXs,
                    ),
                    child: Text(
                      '${i + 1}. ${widget.words[i]}',
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: tokens.foreground,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          Text(
            'Write the words on paper, in order. Keep the paper somewhere '
            'other than where your Quark is, such as with a family member or '
            'in a safe. Quark does not keep these words and nobody, '
            'including Autobutler, can get them back for you.',
            style: body,
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton(
              key: const ValueKey('backup_recovery_key_continue'),
              onPressed: widget.onContinue,
              child: const Text('I wrote it down'),
            ),
          ),
        ] else ...[
          Text(
            'To make sure the paper is right, type these words from it.',
            style: body,
          ),
          for (var i = 0; i < widget.checkIndexes.length; i++)
            TextField(
              key: ValueKey(
                'backup_recovery_key_check_${widget.checkIndexes[i] + 1}',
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
            ),
          if (error != null)
            Text(
              error,
              key: const ValueKey('backup_recovery_key_error'),
              style: theme.textTheme.bodyMedium?.copyWith(color: tokens.error),
            ),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingXs,
            children: [
              if (busy) const QuarkLoader(size: 20),
              if (onBack != null)
                TextButton(
                  key: const ValueKey('backup_recovery_key_back'),
                  onPressed: busy ? null : onBack,
                  child: const Text('Show the words again'),
                ),
              FilledButton(
                key: const ValueKey('backup_recovery_key_confirm'),
                onPressed: busy
                    ? null
                    : () => widget.onConfirm([
                        for (final controller in _typed)
                          controller.text.trim().toLowerCase(),
                      ]),
                child: const Text('Finish'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
