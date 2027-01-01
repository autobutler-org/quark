import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/recovery_phrase_file.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Shows the recovery phrase and requires acknowledgement before proceeding.
///
/// The guidance and the buttons have to agree. This screen used to warn
/// "don't store it digitally on this device" directly above a Copy button,
/// which is a contradiction on the one screen where a user is deciding
/// whether to trust the thing they just set up (#2023). A password manager is
/// a good home for a recovery phrase; the clipboard of the machine you sign
/// in from is not, and a saved file is plain, unprotected text, so the copy
/// next to the buttons states both plainly.
class RecoveryPhraseStep extends StatefulWidget {
  final String phrase;
  final String? username;
  final bool acknowledged;
  final ValueChanged<bool?> onAcknowledgedChanged;
  final VoidCallback onContinue;

  /// Optional byte saver override for tests.
  final RecoveryPhraseByteSaver? saveBytes;

  /// Whether this build runs on the web; injectable for tests.
  final bool isWeb;

  /// Optional clock override for deterministic file dates in tests.
  final DateTime Function()? now;

  const RecoveryPhraseStep({
    super.key,
    required this.phrase,
    this.username,
    required this.acknowledged,
    required this.onAcknowledgedChanged,
    required this.onContinue,
    this.saveBytes,
    this.isWeb = kIsWeb,
    this.now,
  });

  @override
  State<RecoveryPhraseStep> createState() => _RecoveryPhraseStepState();
}

class _RecoveryPhraseStepState extends State<RecoveryPhraseStep> {
  bool _saving = false;
  bool _saved = false;
  String? _saveError;

  Future<void> _saveToFile() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saved = false;
      _saveError = null;
    });
    try {
      final outcome = await saveRecoveryPhraseFile(
        phrase: widget.phrase,
        username: widget.username,
        savedAt: widget.now?.call(),
        isWeb: widget.isWeb,
        saveBytes: widget.saveBytes,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saved = outcome == RecoveryPhraseSaveOutcome.saved;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = recoveryPhraseSaveError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          QuarkIcons.key,
          size: 56,
          color: theme.colorScheme.primary,
          semanticLabel: 'Recovery phrase',
        ),
        const SizedBox(height: 16),
        Text(
          'Save your recovery phrase',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          'This phrase is the only way to reset your password if you forget '
          'it. It will not be shown again — write it down, save it in a '
          'password manager, or save it as a file.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),

        Semantics(
          label: 'Recovery phrase: ${widget.phrase}',
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              children: [
                SelectableText(
                  widget.phrase,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.2,
                    height: 1.8,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    CopyButton(
                      text: widget.phrase,
                      icon: QuarkIcons.content_copy,
                      variant: CopyButtonVariant.outlined,
                      label: 'Copy to a password manager',
                      unavailableReason: clipboardUnavailableReason,
                      onCopy: (value) => copyToClipboard(
                        context,
                        value,
                        message: 'Recovery phrase copied to clipboard',
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('recovery_phrase_save'),
                      onPressed: _saving ? null : _saveToFile,
                      icon: _saving
                          ? const QuarkLoader(size: 16)
                          : const Icon(QuarkIcons.save, size: 16),
                      label: const Text('Save to a file'),
                    ),
                  ],
                ),
                if (_saved) ...[
                  const SizedBox(height: 8),
                  Row(
                    key: const ValueKey('recovery_phrase_saved'),
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        QuarkIcons.check_circle_outline,
                        size: 16,
                        color: tokens.success,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          recoveryPhraseSavedMessage,
                          style: theme.textTheme.bodySmall,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                ],
                if (_saveError != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: const ValueKey('recovery_phrase_save_error'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _saveError!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  'The clipboard is shared with everything on this device — '
                  'paste it into your password manager, then copy something '
                  'else. A saved file is plain, unprotected text, so keep it '
                  'somewhere safe.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),

        CheckboxListTile(
          value: widget.acknowledged,
          onChanged: widget.onAcknowledgedChanged,
          title: const Text('I have saved my recovery phrase somewhere safe.'),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
        ),
        const SizedBox(height: 16),

        FilledButton(
          onPressed: widget.acknowledged ? widget.onContinue : null,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}
