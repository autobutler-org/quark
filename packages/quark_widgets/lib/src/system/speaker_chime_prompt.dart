import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// Asks whether the chime played on a newly paired speaker (#5466), so a
/// neighbor's speaker paired by mistake is forgotten before any music
/// plays there: *"Did you hear the chime from Kitchen Speaker?"* with
/// **Yes, keep this speaker** and **No — forget it**.
///
/// Data in, callbacks out: the caller keeps or forgets the speaker and
/// composes any error sentence.
///
/// Key prefixes: `speaker_chime_prompt`, `speaker_chime_keep`,
/// `speaker_chime_forget`, `speaker_chime_replay`, `speaker_chime_busy` and
/// `speaker_chime_error`.
///
/// ```dart
/// SpeakerChimePrompt(
///   speakerName: 'Kitchen Speaker',
///   onKeep: controller.keep,
///   onForget: controller.notMine,
/// );
/// ```
class SpeakerChimePrompt extends StatelessWidget {
  /// Creates the prompt for the speaker named [speakerName].
  const SpeakerChimePrompt({
    required this.speakerName,
    this.isBusy = false,
    this.error,
    this.onKeep,
    this.onForget,
    this.onPlayAgain,
    super.key,
  });

  /// The friendly name of the speaker just paired.
  final String speakerName;

  /// Whether keeping, forgetting or replaying is running. Disables the
  /// buttons.
  final bool isBusy;

  /// Caller-composed error sentence for a failed action, or null.
  final String? error;

  /// Keeps the speaker. Null disables the button.
  final VoidCallback? onKeep;

  /// Forgets the speaker. Null disables the button.
  final VoidCallback? onForget;

  /// Plays the chime again. Null hides the button.
  final VoidCallback? onPlayAgain;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('speaker_chime_prompt'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Did you hear the chime from $speakerName?',
              style: theme.textTheme.titleMedium?.copyWith(
                color: tokens.cardForeground,
              ),
            ),
            SizedBox(height: tokens.spacingXs),
            Text(
              "If you didn't, it may be a neighbor's speaker. Forget it before "
              'any music plays there.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.secondaryForeground,
              ),
            ),
            SizedBox(height: tokens.spacingMd),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton(
                  key: const ValueKey('speaker_chime_keep'),
                  onPressed: isBusy ? null : onKeep,
                  child: const Text('Yes, keep this speaker'),
                ),
                OutlinedButton(
                  key: const ValueKey('speaker_chime_forget'),
                  onPressed: isBusy ? null : onForget,
                  child: const Text('No — forget it'),
                ),
                if (onPlayAgain != null)
                  TextButton(
                    key: const ValueKey('speaker_chime_replay'),
                    onPressed: isBusy ? null : onPlayAgain,
                    child: const Text('Play the chime again'),
                  ),
                if (isBusy)
                  const QuarkLoader(
                    key: ValueKey('speaker_chime_busy'),
                    size: 20,
                  ),
              ],
            ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                error!,
                key: const ValueKey('speaker_chime_error'),
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
