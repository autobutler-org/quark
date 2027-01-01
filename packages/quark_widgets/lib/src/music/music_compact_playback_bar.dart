import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// Compact anchored playback bar for the audio player on phones while lyrics
/// fill the screen.
///
/// Renders a scrubber slider with elapsed and total time above a centered row
/// of Previous, Play/Pause, and Next controls — keeping transport controls one
/// thumb-tap away without crowding the lyrics above. All state comes in as
/// immutable fields and every action calls back out. Nothing animates.
///
/// Key prefixes: `music_compact_playback_bar` on the bar,
/// `music_compact_scrubber` on the slider, `music_queue_previous` on Previous,
/// `music_compact_play` on Play/Pause, and `music_queue_next` on Next.
///
/// ```dart
/// MusicCompactPlaybackBar(
///   position: const Duration(seconds: 42),
///   duration: const Duration(minutes: 3, seconds: 15),
///   isPlaying: true,
///   onTogglePlay: togglePlay,
///   onSeek: seekTo,
///   onPrevious: playPrevious,
///   onNext: playNext,
/// );
/// ```
class MusicCompactPlaybackBar extends StatelessWidget {
  /// Creates a compact anchored playback bar.
  const MusicCompactPlaybackBar({
    required this.position,
    required this.duration,
    required this.isPlaying,
    this.onTogglePlay,
    this.onSeek,
    this.onPrevious,
    this.onNext,
    super.key,
  });

  /// Current playback position.
  final Duration position;

  /// Total track length.
  final Duration duration;

  /// Whether audio is currently playing.
  final bool isPlaying;

  /// Called when Play/Pause is pressed. Null disables the button.
  final VoidCallback? onTogglePlay;

  /// Called with the chosen timestamp when the listener scrubs the slider.
  /// Null disables scrubbing.
  final ValueChanged<Duration>? onSeek;

  /// Called when Previous is pressed. Null disables the button.
  final VoidCallback? onPrevious;

  /// Called when Next is pressed. Null disables the button.
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final durationMs = duration.inMilliseconds;
    final progress = durationMs > 0
        ? (position.inMilliseconds / durationMs).clamp(0.0, 1.0)
        : 0.0;
    final onSeek = this.onSeek;
    return Material(
      key: const ValueKey('music_compact_playback_bar'),
      color: tokens.card,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacingMd,
          tokens.spacingXs,
          tokens.spacingMd,
          tokens.spacingSm,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  _formatCompactTime(position),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 4,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14,
                      ),
                    ),
                    child: Slider(
                      key: const ValueKey('music_compact_scrubber'),
                      value: progress,
                      semanticFormatterCallback: (v) =>
                          'Playback position '
                          '${_formatCompactTime(duration * v)}',
                      onChanged: onSeek == null || durationMs <= 0
                          ? null
                          : (v) => onSeek(
                              Duration(milliseconds: (v * durationMs).round()),
                            ),
                    ),
                  ),
                ),
                Text(
                  _formatCompactTime(duration),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  key: const ValueKey('music_queue_previous'),
                  tooltip: 'Previous (Shift+←)',
                  iconSize: 28,
                  icon: const Icon(QuarkIcons.skip_previous),
                  onPressed: onPrevious,
                ),
                SizedBox(width: tokens.spacingMd),
                IconButton.filled(
                  key: const ValueKey('music_compact_play'),
                  tooltip: isPlaying ? 'Pause (Space)' : 'Play (Space)',
                  onPressed: onTogglePlay,
                  icon: Icon(
                    isPlaying ? QuarkIcons.pause : QuarkIcons.play_arrow,
                  ),
                  iconSize: 28,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(
                      kMinInteractiveDimension,
                      kMinInteractiveDimension,
                    ),
                    backgroundColor: tokens.primary,
                    foregroundColor: tokens.primaryForeground,
                  ),
                ),
                SizedBox(width: tokens.spacingMd),
                IconButton(
                  key: const ValueKey('music_queue_next'),
                  tooltip: 'Next (Shift+→)',
                  iconSize: 28,
                  icon: const Icon(QuarkIcons.skip_next),
                  onPressed: onNext,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Formats [d] as `M:SS` or `H:MM:SS`.
String _formatCompactTime(Duration d) {
  final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '$minutes:$seconds';
}
