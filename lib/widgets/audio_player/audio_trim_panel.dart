import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// The audio player's trim row (#4930): a `TrimBar` over [player]'s
/// recording, following its position. Dragging a handle moves the clip's
/// [start] or [end] through [onStartChanged] or [onEndChanged] and seeks
/// [player] there, so what is heard is where the clip will be cut, as in
/// the video viewer.
class AudioTrimPanel extends StatelessWidget {
  /// Creates the trim row for [player] selecting [start] to [end].
  const AudioTrimPanel({
    required this.player,
    required this.start,
    required this.end,
    required this.onStartChanged,
    required this.onEndChanged,
    super.key,
  });

  /// The player whose recording is cut, and which a drag seeks.
  final VideoPlayerController player;

  /// Where the clip starts, as a fraction of the recording.
  final double start;

  /// Where the clip ends, as a fraction of the recording.
  final double end;

  /// Called with the start's new fraction.
  final ValueChanged<double> onStartChanged;

  /// Called with the end's new fraction.
  final ValueChanged<double> onEndChanged;

  void _seek(double fraction) {
    final ms = (fraction * player.value.duration.inMilliseconds).round();
    player.seekTo(Duration(milliseconds: ms));
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: player,
      builder: (context, value, _) {
        final totalMs = value.duration.inMilliseconds;
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: TrimBar(
            key: const ValueKey('audio_player_trim_bar'),
            start: start,
            end: end,
            position: totalMs > 0
                ? value.position.inMilliseconds / totalMs
                : 0.0,
            duration: value.duration,
            onStartChanged: (v) {
              onStartChanged(v);
              _seek(v);
            },
            onEndChanged: (v) {
              onEndChanged(v);
              _seek(v);
            },
          ),
        );
      },
    );
  }
}
