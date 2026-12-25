import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';
import 'offsite_backup_tone.dart';

/// The off-site copy card: one line saying how the copy kept away from home
/// is doing, one line saying what happens next, and the actions.
///
/// [headline] and [detail] are the caller's words, and [tone] colors the dot
/// beside the headline. Every callback that is null draws no button, which is
/// how a Quark with no bucket shows only **Set up** and one with a bucket
/// shows the other three. [isCopying] draws a small loader beside the
/// headline.
///
/// While [isLoading] is true and [headline] is null, the card is a
/// [QuarkLoader]. [error] is rendered as given. The card never composes an
/// error sentence.
///
/// Key prefixes: `offsite_backup_card` on the frame, `offsite_backup_loading`
/// on the loader, `offsite_backup_headline`, `offsite_backup_detail` and
/// `offsite_backup_error` on the lines, `offsite_backup_copying` on the small
/// loader, and `offsite_backup_set_up`, `offsite_backup_back_up_now`,
/// `offsite_backup_change` and `offsite_backup_turn_off` on the buttons.
///
/// ```dart
/// OffsiteBackupCard(
///   headline: 'Last copy: today at 3:12 AM',
///   detail: 'Next copy tonight, between 1 and 6 in the morning.',
///   tone: OffsiteBackupTone.good,
///   onBackUpNow: controller.backUpNow,
///   onChange: openSetup,
///   onTurnOff: confirmTurnOff,
/// )
/// ```
class OffsiteBackupCard extends StatelessWidget {
  /// Creates the card.
  const OffsiteBackupCard({
    this.headline,
    this.detail,
    this.tone = OffsiteBackupTone.neutral,
    this.isCopying = false,
    this.isLoading = false,
    this.error,
    this.onSetUp,
    this.onBackUpNow,
    this.onChange,
    this.onTurnOff,
    super.key,
  });

  /// The status in one line. Null before the first answer.
  final String? headline;

  /// What happens next, or what to do. Null draws no second line.
  final String? detail;

  /// The color of the dot beside [headline].
  final OffsiteBackupTone tone;

  /// Whether a copy is running now.
  final bool isCopying;

  /// Whether the first load is still in flight.
  final bool isLoading;

  /// The error sentence the caller built. Null draws none.
  final String? error;

  /// Called when Set up is tapped. Null draws no button.
  final VoidCallback? onSetUp;

  /// Called when Back up now is tapped. Null draws no button.
  final VoidCallback? onBackUpNow;

  /// Called when Change is tapped. Null draws no button.
  final VoidCallback? onChange;

  /// Called when Turn off is tapped. Null draws no button.
  final VoidCallback? onTurnOff;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final headline = this.headline;
    final detail = this.detail;
    final error = this.error;
    final onSetUp = this.onSetUp;
    final onBackUpNow = this.onBackUpNow;
    final onChange = this.onChange;
    final onTurnOff = this.onTurnOff;
    final dot = switch (tone) {
      OffsiteBackupTone.neutral => tokens.mutedForeground,
      OffsiteBackupTone.good => tokens.success,
      OffsiteBackupTone.attention => tokens.warning,
      OffsiteBackupTone.problem => tokens.error,
    };
    final buttons = <Widget>[
      if (onSetUp != null)
        FilledButton(
          key: const ValueKey('offsite_backup_set_up'),
          onPressed: onSetUp,
          child: const Text('Set up'),
        ),
      if (onBackUpNow != null)
        OutlinedButton(
          key: const ValueKey('offsite_backup_back_up_now'),
          onPressed: onBackUpNow,
          child: const Text('Back up now'),
        ),
      if (onChange != null)
        TextButton(
          key: const ValueKey('offsite_backup_change'),
          onPressed: onChange,
          child: const Text('Change'),
        ),
      if (onTurnOff != null)
        TextButton(
          key: const ValueKey('offsite_backup_turn_off'),
          onPressed: onTurnOff,
          child: const Text('Turn off'),
        ),
    ];

    return DecoratedBox(
      key: const ValueKey('offsite_backup_card'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusLg),
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingSm,
          children: [
            Text(
              'A copy away from home',
              style: theme.textTheme.titleMedium?.copyWith(
                color: tokens.cardForeground,
              ),
            ),
            if (headline == null && isLoading)
              const SizedBox(
                height: 48,
                child: Center(
                  child: QuarkLoader(
                    key: ValueKey('offsite_backup_loading'),
                    size: 20,
                  ),
                ),
              ),
            if (headline != null)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: tokens.spacingSm,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: dot,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox.square(dimension: 10),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      headline,
                      key: const ValueKey('offsite_backup_headline'),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: tokens.cardForeground,
                      ),
                    ),
                  ),
                  if (isCopying)
                    const QuarkLoader(
                      key: ValueKey('offsite_backup_copying'),
                      size: 20,
                    ),
                ],
              ),
            if (headline != null && detail != null)
              Text(
                detail,
                key: const ValueKey('offsite_backup_detail'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
            if (error != null)
              Text(
                error,
                key: const ValueKey('offsite_backup_error'),
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
              ),
            if (buttons.isNotEmpty)
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingXs,
                children: buttons,
              ),
          ],
        ),
      ),
    );
  }
}
