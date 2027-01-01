// cspell:ignore unmuting

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark/utils/playback_time.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/services/music_engine.dart';

/// Transport controls for the audio player: scrubber, seek, play/pause, mute,
/// volume and playback speed. Mute is the caller's, [muted] in and
/// [onToggleMute] out, so that unmuting goes back to the leveled volume
/// (#4765) rather than to full. So is the volume level, [volume] in and
/// [onVolume] out, which a [MusicVolumeControl] shows as a slider on a
/// computer only (#6087). So is the speed, [speed] in and [onSpeed] out, which long audio
/// keeps on the device (#4931). Long audio has skip buttons of its own, so
/// [showSeekButtons] can leave the ten-second ones out. Play and pause are
/// the caller's too, [onTogglePlay], so a platform that refuses to start
/// playback leaves the track paused rather than throwing. A recording with
/// [peaks] (#4929) shows its waveform as the scrubber, tapped or dragged to
/// seek; one without keeps the plain progress bar.
class AudioControls extends StatefulWidget {
  /// The music engine playing the track.
  final MusicEngine controller;

  /// Whether the player is muted.
  final bool muted;

  /// Called when the mute button is pressed.
  final VoidCallback onToggleMute;

  /// The volume level, 0 to 1.
  final double volume;

  /// Called with the level picked on the volume slider.
  final ValueChanged<double> onVolume;

  /// Called when the play/pause button is pressed.
  final VoidCallback onTogglePlay;

  /// The speed playing now.
  final double speed;

  /// The speeds the speed menu offers.
  final List<double> speeds;

  /// Called with the speed picked.
  final ValueChanged<double> onSpeed;

  /// Whether the ten-second back and forward buttons show.
  final bool showSeekButtons;

  /// The recording's waveform, each peak from 0 to 1, or null for the plain
  /// progress bar.
  final List<double>? peaks;

  const AudioControls({
    super.key,
    required this.controller,
    required this.muted,
    required this.onToggleMute,
    required this.volume,
    required this.onVolume,
    required this.onTogglePlay,
    required this.speed,
    required this.speeds,
    required this.onSpeed,
    this.showSeekButtons = true,
    this.peaks,
  });

  @override
  State<AudioControls> createState() => _AudioControlsState();
}

class _AudioControlsState extends State<AudioControls> {
  Timer? _positionTimer;

  @override
  void initState() {
    super.initState();
    _positionTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _positionTimer?.cancel();
    super.dispose();
  }

  Future<void> _seekBy(Duration delta) async {
    final value = widget.controller.value;
    final target = value.position + delta;
    if (target < Duration.zero) {
      await widget.controller.seekTo(Duration.zero);
    } else if (target > value.duration) {
      await widget.controller.seekTo(value.duration);
    } else {
      await widget.controller.seekTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.controller.value;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isPlaying = value.playing;
    final position = value.position;
    final duration = value.duration;
    final peaks = widget.peaks;
    final progress = duration.inMilliseconds > 0
        ? position.inMilliseconds / duration.inMilliseconds
        : 0.0;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              QuarkIcons.music_note,
              size: 120,
              color: colors.primary.withValues(alpha: 0.3),
            ),
            const SizedBox(height: 32),
            if (peaks != null)
              MusicWaveformScrubber(
                peaks: peaks,
                position: position,
                duration: duration,
                onSeek: widget.controller.seekTo,
              )
            else
              SliderTheme(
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
                  value: progress.clamp(0.0, 1.0),
                  semanticFormatterCallback: (v) =>
                      'Playback position ${formatPlaybackTime(duration * v)}',
                  onChanged: (v) {
                    final target = Duration(
                      milliseconds: (v * duration.inMilliseconds).round(),
                    );
                    widget.controller.seekTo(target);
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    formatPlaybackTime(position),
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    formatPlaybackTime(duration),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.showSeekButtons) ...[
                  IconButton(
                    tooltip: 'Back 10 seconds (←)',
                    onPressed: () => _seekBy(const Duration(seconds: -10)),
                    icon: const Icon(QuarkIcons.replay_10),
                    iconSize: 28,
                  ),
                  const SizedBox(width: 12),
                ],
                IconButton.filled(
                  tooltip: isPlaying ? 'Pause (Space)' : 'Play (Space)',
                  onPressed: widget.onTogglePlay,
                  icon: Icon(
                    isPlaying ? QuarkIcons.pause : QuarkIcons.play_arrow,
                  ),
                  iconSize: 40,
                  // The theme's icon color would otherwise override the
                  // filled button's own: a slate glyph on the accent (#3257).
                  style: IconButton.styleFrom(
                    padding: const EdgeInsets.all(16),
                    foregroundColor: QuarkTokens.of(context).primaryForeground,
                  ),
                ),
                if (widget.showSeekButtons) ...[
                  const SizedBox(width: 12),
                  IconButton(
                    tooltip: 'Forward 10 seconds (→)',
                    onPressed: () => _seekBy(const Duration(seconds: 10)),
                    icon: const Icon(QuarkIcons.forward_10),
                    iconSize: 28,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                MusicVolumeControl(
                  volume: widget.volume,
                  muted: widget.muted,
                  onToggleMute: widget.onToggleMute,
                  onVolumeChanged: widget.onVolume,
                ),
                QuarkPlaybackSpeedMenu(
                  key: const ValueKey('audio_player_speed'),
                  speed: widget.speed,
                  speeds: widget.speeds,
                  onSelected: widget.onSpeed,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
