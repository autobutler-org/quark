import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// A thin horizontal countdown line along the bottom of a paged book while
/// automatic page turning is active (#4915).
///
/// [progress] runs from `0.0` at the start of the page to `1.0` when the page
/// turns. While [isPaused] is true, the bar holds its fill in
/// `tokens.mutedForeground` rather than `tokens.primary` so paused state is
/// visible at a glance. It uses a determinate indicator with no implicit
/// animations of its own, so it honors reduced motion cleanly.
///
/// Key prefix: `book_auto_advance_countdown` on the progress indicator.
///
/// ```dart
/// QuarkBookCountdownLine(
///   progress: controller.autoAdvanceProgress,
///   isPaused: controller.autoAdvancePaused,
/// );
/// ```
class QuarkBookCountdownLine extends StatelessWidget {
  /// Creates a thin countdown line showing [progress] from 0 to 1.
  const QuarkBookCountdownLine({
    required this.progress,
    this.isPaused = false,
    super.key,
  });

  /// Thickness of the countdown line in logical pixels.
  static const double height = 3;

  /// Fraction of the current page's reading time elapsed, from 0.0 to 1.0.
  final double progress;

  /// Whether automatic page turning is currently paused.
  final bool isPaused;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final clamped = progress.clamp(0.0, 1.0);
    final fillColor = isPaused ? tokens.mutedForeground : tokens.primary;

    return Semantics(
      label: isPaused ? 'Auto page turn paused' : 'Auto page turn countdown',
      value: '${(clamped * 100).round()}%',
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: LinearProgressIndicator(
          key: const ValueKey('book_auto_advance_countdown'),
          value: clamped,
          minHeight: height,
          backgroundColor: tokens.border,
          valueColor: AlwaysStoppedAnimation<Color>(fillColor),
        ),
      ),
    );
  }
}
