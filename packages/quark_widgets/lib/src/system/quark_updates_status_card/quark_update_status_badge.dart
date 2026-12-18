import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/quark_update_status.dart';
import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';

/// Semantic icon or activity indicator paired with the plain-language status
/// [headline] inside `QuarkUpdatesStatusCard`.
///
/// Honors `reduceMotionOf(context)`: status transitions switch immediately when
/// reduced motion is requested, and `QuarkLoader` pulses softly instead of
/// spinning while an update is installing.
class QuarkUpdateStatusBadge extends StatelessWidget {
  /// Creates a status badge for [state] labeled [headline].
  const QuarkUpdateStatusBadge({
    required this.state,
    required this.headline,
    super.key,
  });

  /// Visual state controlling the icon and accent token.
  final QuarkUpdateState state;

  /// Plain-language status headline, such as `"Up to date"` or `"Update ready"`.
  final String headline;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final reduced = reduceMotionOf(context);
    final accent = switch (state) {
      QuarkUpdateState.upToDate => tokens.success,
      QuarkUpdateState.updateReady ||
      QuarkUpdateState.installing => tokens.primary,
      QuarkUpdateState.deferred ||
      QuarkUpdateState.rolledBack => tokens.warning,
      QuarkUpdateState.failed => tokens.error,
      QuarkUpdateState.idle ||
      QuarkUpdateState.unavailable => tokens.secondaryForeground,
    };
    final icon = switch (state) {
      QuarkUpdateState.upToDate => QuarkIcons.check_circle_outline,
      QuarkUpdateState.updateReady => QuarkIcons.download_outlined,
      QuarkUpdateState.installing => QuarkIcons.update,
      QuarkUpdateState.deferred => QuarkIcons.schedule_rounded,
      QuarkUpdateState.rolledBack => QuarkIcons.restore,
      QuarkUpdateState.failed => QuarkIcons.error_outline,
      QuarkUpdateState.idle => QuarkIcons.update,
      QuarkUpdateState.unavailable => QuarkIcons.info_outline,
    };

    return DecoratedBox(
      key: const ValueKey('updates_status_badge'),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingSm + tokens.spacingXs,
          vertical: tokens.spacingSm,
        ),
        child: AnimatedSwitcher(
          duration: reduced ? Duration.zero : const Duration(milliseconds: 200),
          child: Row(
            key: ValueKey('${state.name}_$headline'),
            mainAxisSize: MainAxisSize.min,
            children: [
              if (state == QuarkUpdateState.installing)
                const QuarkLoader(size: 18)
              else
                Icon(icon, size: 20, color: accent),
              SizedBox(width: tokens.spacingSm),
              Flexible(
                child: Text(
                  headline,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: tokens.cardForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
