import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_playback_speed_menu.dart';
import '../music/music_audiobook_controls/music_sleep_timer_button.dart';
import '../theme/quark_tokens.dart';

/// Compact on-screen controls shown along the bottom of the book reader while
/// Read Aloud is active (#4912).
///
/// Offers previous/next sentence, a prominent play/pause button, playback speed
/// (`QuarkPlaybackSpeedMenu`), a sleep timer (`MusicSleepTimerButton`), voice
/// selection, and stop. When [error] is non-null (for example when the next
/// chapter cannot be loaded while offline), a plain status line sits above the
/// controls with an optional **Retry** button.
///
/// Colors, radii, and spacing come from `QuarkTokens.of(context)`. Every
/// button clears the 48dp touch guideline, nothing animates, and controls wrap
/// onto a second centered row on narrow phones or large text scales so the bar
/// never overflows.
///
/// Key prefixes: `book_read_aloud_bar` on the surface,
/// `book_read_aloud_previous`, `book_read_aloud_play_pause`,
/// `book_read_aloud_next`, `book_read_aloud_speed`, `book_read_aloud_sleep`,
/// `book_read_aloud_voice`, `book_read_aloud_stop`, `book_read_aloud_error`,
/// and `book_read_aloud_retry`.
///
/// ```dart
/// QuarkBookReadAloudBar(
///   isPlaying: controller.isPlaying,
///   speed: controller.speed,
///   speeds: const [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0],
///   onPreviousSentence: controller.previousSentence,
///   onTogglePlayPause: controller.togglePlayPause,
///   onNextSentence: controller.nextSentence,
///   onSpeedSelected: controller.setSpeed,
///   sleepRemaining: controller.sleepRemaining,
///   sleepAtChapterEnd: controller.sleepAtChapterEnd,
///   onSleepAfter: controller.setSleepAfter,
///   onSleepAtChapterEnd: controller.setSleepAtChapterEnd,
///   onSleepOff: controller.cancelSleepTimer,
///   onOpenVoices: openVoices,
///   onStop: controller.stop,
/// );
/// ```
class QuarkBookReadAloudBar extends StatelessWidget {
  /// Creates the Read Aloud bottom control bar.
  const QuarkBookReadAloudBar({
    required this.isPlaying,
    required this.speed,
    required this.onTogglePlayPause,
    required this.onSpeedSelected,
    required this.onSleepAfter,
    required this.onSleepOff,
    required this.onStop,
    this.speeds = defaultSpeeds,
    this.sleepAfter = defaultSleepAfter,
    this.sleepRemaining,
    this.sleepAtChapterEnd = false,
    this.onPreviousSentence,
    this.onNextSentence,
    this.onSleepAtChapterEnd,
    this.onOpenVoices,
    this.error,
    this.onRetry,
    super.key,
  });

  /// Minimum square button target, clearing the 48dp guideline.
  static const double minButtonSize = 48;

  /// Playback speeds offered when the caller does not pass [speeds].
  static const List<double> defaultSpeeds = [
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
  ];

  /// Sleep timer durations offered when the caller does not pass [sleepAfter].
  static const List<Duration> defaultSleepAfter = [
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(minutes: 60),
  ];

  /// Whether Read Aloud is actively speaking rather than paused.
  final bool isPlaying;

  /// Current playback speed multiplier (`0.5`–`3.0`).
  final double speed;

  /// Speeds offered in the speed menu.
  final List<double> speeds;

  /// Sleep timer durations offered in the sleep menu.
  final List<Duration> sleepAfter;

  /// Remaining sleep timer countdown, or null when no timed countdown is set.
  final Duration? sleepRemaining;

  /// Whether the sleep timer is set to pause at the end of the current chapter.
  final bool sleepAtChapterEnd;

  /// Called when the reader taps Previous sentence; null disables the button.
  final VoidCallback? onPreviousSentence;

  /// Called when the reader taps Play or Pause.
  final VoidCallback onTogglePlayPause;

  /// Called when the reader taps Next sentence; null disables the button.
  final VoidCallback? onNextSentence;

  /// Called when the reader picks a playback speed.
  final ValueChanged<double> onSpeedSelected;

  /// Called when the reader picks a timed sleep duration.
  final ValueChanged<Duration> onSleepAfter;

  /// Called when the reader picks End of chapter; null omits the row.
  final VoidCallback? onSleepAtChapterEnd;

  /// Called when the reader turns off an active sleep timer.
  final VoidCallback onSleepOff;

  /// Called when the reader taps Voice to open the voice picker; null hides
  /// the button.
  final VoidCallback? onOpenVoices;

  /// Called when the reader taps Stop to exit Read Aloud mode.
  final VoidCallback onStop;

  /// Optional plain-language error or notice produced by the app's `Errors`.
  final String? error;

  /// Optional retry action shown beside [error] when non-null.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    const buttonStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.square(minButtonSize)),
    );
    final playButtonStyle = IconButton.styleFrom(
      minimumSize: const Size.square(minButtonSize),
      backgroundColor: tokens.primary,
      foregroundColor: tokens.primaryForeground,
    );
    final errorMessage = error;
    final retry = onRetry;

    return Material(
      key: const ValueKey('book_read_aloud_bar'),
      color: tokens.card,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        side: BorderSide(color: tokens.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingSm,
          vertical: tokens.spacingXs,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (errorMessage != null && errorMessage.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(
                  left: tokens.spacingSm,
                  right: tokens.spacingSm,
                  bottom: tokens.spacingXs,
                ),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingXs,
                  children: [
                    Text(
                      errorMessage,
                      key: const ValueKey('book_read_aloud_error'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.error,
                      ),
                    ),
                    if (retry != null)
                      TextButton(
                        key: const ValueKey('book_read_aloud_retry'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(minButtonSize, minButtonSize),
                        ),
                        onPressed: retry,
                        child: const Text('Retry'),
                      ),
                  ],
                ),
              ),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: tokens.spacingXs,
              runSpacing: tokens.spacingXs,
              children: [
                IconButton(
                  key: const ValueKey('book_read_aloud_previous'),
                  tooltip: 'Previous sentence',
                  icon: const Icon(QuarkIcons.skip_previous),
                  color: tokens.foreground,
                  style: buttonStyle,
                  onPressed: onPreviousSentence,
                ),
                IconButton(
                  key: const ValueKey('book_read_aloud_play_pause'),
                  tooltip: isPlaying ? 'Pause' : 'Play',
                  icon: Icon(
                    isPlaying ? QuarkIcons.pause : QuarkIcons.play_arrow,
                  ),
                  style: playButtonStyle,
                  onPressed: onTogglePlayPause,
                ),
                IconButton(
                  key: const ValueKey('book_read_aloud_next'),
                  tooltip: 'Next sentence',
                  icon: const Icon(QuarkIcons.skip_next),
                  color: tokens.foreground,
                  style: buttonStyle,
                  onPressed: onNextSentence,
                ),
                QuarkPlaybackSpeedMenu(
                  key: const ValueKey('book_read_aloud_speed'),
                  speed: speed,
                  speeds: speeds,
                  onSelected: onSpeedSelected,
                  textStyle: theme.textTheme.labelLarge?.copyWith(
                    color: tokens.foreground,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                MusicSleepTimerButton(
                  key: const ValueKey('book_read_aloud_sleep'),
                  remaining: sleepRemaining,
                  atChapterEnd: sleepAtChapterEnd,
                  after: sleepAfter,
                  onSleepAfter: onSleepAfter,
                  onSleepAtChapterEnd: onSleepAtChapterEnd,
                  onSleepOff: onSleepOff,
                ),
                if (onOpenVoices != null)
                  IconButton(
                    key: const ValueKey('book_read_aloud_voice'),
                    tooltip: 'Voice',
                    icon: const Icon(QuarkIcons.reader_read_aloud),
                    color: tokens.foreground,
                    style: buttonStyle,
                    onPressed: onOpenVoices,
                  ),
                IconButton(
                  key: const ValueKey('book_read_aloud_stop'),
                  tooltip: 'Stop reading aloud',
                  icon: const Icon(QuarkIcons.close),
                  color: tokens.secondaryForeground,
                  style: buttonStyle,
                  onPressed: onStop,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
