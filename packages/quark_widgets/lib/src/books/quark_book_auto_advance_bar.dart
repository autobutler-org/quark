import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Compact on-screen controls shown while hands-free reading (auto-scroll or
/// auto page turn) is active (#4915).
///
/// Offers slower, faster, pause/resume, and stop buttons alongside the current
/// reading speed in words per minute ([wordsPerMinute]). A null [onSlower] or
/// [onFaster] disables that button at the configured speed bounds.
///
/// Colors, radii, and spacing come from `QuarkTokens.of(context)`. Every
/// button clears the 48dp touch guideline, and the speed readout stays on a
/// single line so the pill never overflows on a narrow phone.
///
/// Key prefixes: `book_auto_advance_bar` on the pill, `book_auto_advance_slower`,
/// `book_auto_advance_speed`, `book_auto_advance_faster`,
/// `book_auto_advance_pause_resume`, and `book_auto_advance_stop`.
///
/// ```dart
/// QuarkBookAutoAdvanceBar(
///   wordsPerMinute: 250,
///   isPaused: false,
///   onSlower: controller.slowerAutoAdvance,
///   onFaster: controller.fasterAutoAdvance,
///   onTogglePause: controller.toggleAutoAdvancePause,
///   onStop: controller.stopAutoAdvance,
/// );
/// ```
class QuarkBookAutoAdvanceBar extends StatelessWidget {
  /// Creates the floating auto-advance controls at [wordsPerMinute].
  const QuarkBookAutoAdvanceBar({
    required this.wordsPerMinute,
    required this.isPaused,
    required this.onTogglePause,
    required this.onStop,
    this.onSlower,
    this.onFaster,
    super.key,
  });

  /// Minimum height and square button target, clearing the 48dp guideline.
  static const double minButtonSize = 48;

  /// Current reading pace in words per minute.
  final int wordsPerMinute;

  /// Whether auto-advance is paused rather than actively moving.
  final bool isPaused;

  /// Called when the reader taps Slower; null disables the button at the
  /// slowest allowed speed.
  final VoidCallback? onSlower;

  /// Called when the reader taps Faster; null disables the button at the
  /// fastest allowed speed.
  final VoidCallback? onFaster;

  /// Called when the reader taps Pause or Resume.
  final VoidCallback onTogglePause;

  /// Called when the reader taps Stop to leave auto-advance mode.
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    const buttonStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.square(minButtonSize)),
    );
    final statusSuffix = isPaused ? ', paused' : '';

    return Material(
      key: const ValueKey('book_auto_advance_bar'),
      color: tokens.card,
      elevation: 3,
      shape: StadiumBorder(side: BorderSide(color: tokens.border)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: minButtonSize),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: const ValueKey('book_auto_advance_slower'),
              tooltip: 'Slower',
              icon: const Icon(QuarkIcons.remove),
              color: tokens.foreground,
              style: buttonStyle,
              onPressed: onSlower,
            ),
            Flexible(
              child: Semantics(
                liveRegion: true,
                label: '$wordsPerMinute words per minute$statusSuffix',
                child: ExcludeSemantics(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
                    child: Text(
                      '$wordsPerMinute wpm',
                      key: const ValueKey('book_auto_advance_speed'),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: isPaused
                            ? tokens.mutedForeground
                            : tokens.foreground,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('book_auto_advance_faster'),
              tooltip: 'Faster',
              icon: const Icon(QuarkIcons.add),
              color: tokens.foreground,
              style: buttonStyle,
              onPressed: onFaster,
            ),
            IconButton(
              key: const ValueKey('book_auto_advance_pause_resume'),
              tooltip: isPaused ? 'Resume' : 'Pause',
              icon: Icon(isPaused ? QuarkIcons.play_arrow : QuarkIcons.pause),
              color: tokens.primary,
              style: buttonStyle,
              onPressed: onTogglePause,
            ),
            IconButton(
              key: const ValueKey('book_auto_advance_stop'),
              tooltip: 'Stop auto-advance',
              icon: const Icon(QuarkIcons.close),
              color: tokens.secondaryForeground,
              style: buttonStyle,
              onPressed: onStop,
            ),
          ],
        ),
      ),
    );
  }
}
