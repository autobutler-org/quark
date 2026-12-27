import 'package:material_ui/material_ui.dart';

import '../../models/classical_music_models.dart';
import '../../theme/quark_tokens.dart';

/// One movement row inside [ClassicalRecordingCard].
class ClassicalMovementRow extends StatelessWidget {
  /// Creates a movement row for [movement].
  const ClassicalMovementRow({
    required this.movement,
    required this.index,
    required this.showIndex,
    required this.onTap,
    super.key,
  });

  /// Movement metadata.
  final ClassicalMovementItem movement;

  /// One-based movement order shown when [showIndex] is true.
  final int index;

  /// Whether to prefix the label with the movement index.
  final bool showIndex;

  /// Called when the movement row is tapped.
  final ValueChanged<ClassicalMovementItem> onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final number = movement.movementNo > 0 ? movement.movementNo : index;
    final duration = movement.duration;

    return InkWell(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey('classical_movement_${movement.path}'),
      onTap: () => onTap(movement),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingMd,
            vertical: tokens.spacingSm,
          ),
          child: Row(
            children: [
              if (showIndex) ...[
                SizedBox(
                  width: 28,
                  child: Text(
                    '$number.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.mutedForeground,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                SizedBox(width: tokens.spacingXs),
              ],
              Expanded(
                child: Text(
                  movement.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.foreground,
                  ),
                ),
              ),
              if (duration != null && duration > Duration.zero) ...[
                SizedBox(width: tokens.spacingSm),
                Text(
                  formatMovementDuration(duration),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Formats a movement duration as `m:ss` or `h:mm:ss`.
String formatMovementDuration(Duration d) {
  final totalSeconds = d.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final sec = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final min = minutes.toString().padLeft(2, '0');
    return '$hours:$min:$sec';
  }
  return '$minutes:$sec';
}
