import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// The audio player's lyrics: [lyrics]' lines in a `MusicLyricsView`, kept
/// at [player]'s position, and tapping a synced line seeks [player] there.
/// With no [player], while a track loads, the lines stay at their start.
class AudioLyricsPanel extends StatelessWidget {
  /// Creates the panel for [lyrics] following [player].
  const AudioLyricsPanel({required this.lyrics, this.player, super.key});

  /// The lyrics to show.
  final LyricsController lyrics;

  /// The player whose position the lines follow, or null.
  final VideoPlayerController? player;

  @override
  Widget build(BuildContext context) {
    final player = this.player;
    return ListenableBuilder(
      listenable: Listenable.merge([lyrics, ?player]),
      builder: (context, _) => MusicLyricsView(
        key: const ValueKey('audio_player_lyrics_view'),
        lines: lyrics.lines,
        synced: lyrics.synced,
        isLoading: lyrics.isLoading,
        error: lyrics.error,
        position: player?.value.position ?? Duration.zero,
        onSeek: player?.seekTo,
      ),
    );
  }
}
