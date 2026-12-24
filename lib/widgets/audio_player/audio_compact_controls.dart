import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Compact anchored playback bar for `AudioPlayerPage` on phones while lyrics
/// fill the screen, feeding [player]'s live position into
/// `MusicCompactPlaybackBar`.
class AudioCompactControls extends StatefulWidget {
  /// Creates the compact bar following [player].
  const AudioCompactControls({
    required this.player,
    required this.onTogglePlay,
    required this.onPrevious,
    this.onNext,
    super.key,
  });

  /// The active playback engine, or null while a track is loading.
  final MusicEngine? player;

  /// Called when Play/Pause is pressed.
  final VoidCallback onTogglePlay;

  /// Called when Previous is pressed.
  final VoidCallback onPrevious;

  /// Called when Next is pressed. Null disables Next at the end of a queue.
  final VoidCallback? onNext;

  @override
  State<AudioCompactControls> createState() => _AudioCompactControlsState();
}

class _AudioCompactControlsState extends State<AudioCompactControls> {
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

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    if (player == null) {
      return MusicCompactPlaybackBar(
        position: Duration.zero,
        duration: Duration.zero,
        isPlaying: false,
        onPrevious: widget.onPrevious,
        onNext: widget.onNext,
      );
    }
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final value = player.value;
        return MusicCompactPlaybackBar(
          position: value.position,
          duration: value.duration,
          isPlaying: value.playing,
          onTogglePlay: widget.onTogglePlay,
          onSeek: player.seekTo,
          onPrevious: widget.onPrevious,
          onNext: widget.onNext,
        );
      },
    );
  }
}
