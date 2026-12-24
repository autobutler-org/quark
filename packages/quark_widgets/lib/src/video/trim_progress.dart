import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/quark_bar_chip.dart';
import '../theme/quark_tokens.dart';

/// How far a clip being cut from a video has got, with a way to stop it.
///
/// Sits in a viewer's top bar while the clip is saved: a ring filling to
/// [progress] beside the percentage, or a [QuarkLoader] while [progress] is
/// null because the save has not started yet, then a Cancel chip. It never
/// loads or cancels anything itself: [progress] comes in and the caller stops
/// the save when [onCancel] fires. A null [onCancel] disables the chip, for a
/// cancel already on its way.
///
/// Key prefixes: `trim_progress_indicator` on the ring or loader, and
/// `trim_progress_cancel` on the chip.
///
/// ```dart
/// TrimProgress(
///   progress: job.progress,
///   onCancel: controller.isCanceling ? null : controller.cancel,
/// )
/// ```
class TrimProgress extends StatelessWidget {
  /// Creates the progress of a clip at [progress], stopped by [onCancel].
  const TrimProgress({
    required this.progress,
    required this.onCancel,
    this.semanticsLabel = 'Saving clip',
    this.cancelTooltip = 'Stop saving the clip',
    super.key,
  });

  /// From 0 to 1, or null before the save has started.
  final double? progress;

  /// Stops the save. Null disables the Cancel chip.
  final VoidCallback? onCancel;

  /// Screen-reader label for the progress indicator.
  final String semanticsLabel;

  /// Tooltip shown on the Cancel chip.
  final String cancelTooltip;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final progress = this.progress?.clamp(0.0, 1.0);
    final percent = progress == null ? null : (progress * 100).floor();
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: tokens.spacingSm,
      children: [
        Semantics(
          label: semanticsLabel,
          value: percent == null ? null : '$percent%',
          child: SizedBox.square(
            key: const ValueKey('trim_progress_indicator'),
            dimension: 20,
            child: progress == null
                ? const QuarkLoader(size: 20)
                : CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 2.5,
                    color: tokens.primary,
                    backgroundColor: tokens.border,
                  ),
          ),
        ),
        if (percent != null)
          ExcludeSemantics(
            child: Text(
              '$percent%',
              style: TextStyle(
                color: tokens.foreground,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        QuarkBarChip(
          key: const ValueKey('trim_progress_cancel'),
          icon: QuarkIcons.close,
          label: 'Cancel',
          tooltip: cancelTooltip,
          onPressed: onCancel,
        ),
      ],
    );
  }
}
