import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// Step 2 of family-member onboarding (#4450): shows the 16-word recovery
/// phrase once in plain language and requires confirmation before continuing.
class InvitationPhraseStep extends StatelessWidget {
  /// Creates the recovery phrase step.
  const InvitationPhraseStep({
    required this.phrase,
    required this.acknowledged,
    required this.onAcknowledgedChanged,
    required this.onContinue,
    this.onCopyPhrase,
    this.isSubmitting = false,
    super.key,
  });

  /// The 16-word recovery phrase generated on this device.
  final String phrase;

  /// Whether the person confirmed they saved the phrase.
  final bool acknowledged;

  /// Called when the acknowledgement checkbox changes.
  final ValueChanged<bool> onAcknowledgedChanged;

  /// Called when Continue is tapped.
  final VoidCallback onContinue;

  /// Optional callback to copy [phrase] to the clipboard.
  final VoidCallback? onCopyPhrase;

  /// Whether the next transition is running.
  final bool isSubmitting;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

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
        SizedBox(height: tokens.spacingMd),
        Text(
          'Write down your recovery words',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          'These words are the only way back in if you forget your password. '
          'Write them down on paper and keep them somewhere safe — they will '
          'not be shown again.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: tokens.mutedForeground,
          ),
          textAlign: TextAlign.center,
        ),
        SizedBox(height: tokens.spacingLg),
        Semantics(
          label: 'Recovery phrase: $phrase',
          child: Container(
            padding: EdgeInsets.all(tokens.spacingMd),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              children: [
                SelectableText(
                  phrase,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.1,
                    height: 1.8,
                  ),
                  textAlign: TextAlign.center,
                ),
                if (onCopyPhrase != null) ...[
                  SizedBox(height: tokens.spacingMd),
                  OutlinedButton.icon(
                    key: const ValueKey('invite_phrase_copy'),
                    onPressed: onCopyPhrase,
                    icon: const Icon(QuarkIcons.content_copy, size: 18),
                    label: const Text('Copy words'),
                  ),
                ],
              ],
            ),
          ),
        ),
        SizedBox(height: tokens.spacingMd),
        CheckboxListTile(
          key: const ValueKey('invite_phrase_ack'),
          value: acknowledged,
          onChanged: isSubmitting
              ? null
              : (value) => onAcknowledgedChanged(value ?? false),
          title: const Text('I have written down or saved my recovery words.'),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
        ),
        SizedBox(height: tokens.spacingMd),
        FilledButton(
          key: const ValueKey('invite_phrase_continue'),
          onPressed: acknowledged && !isSubmitting ? onContinue : null,
          child: isSubmitting
              ? const QuarkLoader(size: 20)
              : const Text('Continue'),
        ),
      ],
    );
  }
}
