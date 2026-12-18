import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/services/music_engine.dart';

/// The audio player's chapter row: [chapters]' chapter playing at [position]
/// (defaulting to [player]'s position) in a `MusicChapterBar`, whose buttons
/// seek via [onSeek] (defaulting to [player]'s `seekTo`). Tapping the chapter's
/// name calls [onOpenList]. It draws nothing until the chapters have loaded, or
/// when there are none.
class AudioChaptersPanel extends StatelessWidget {
  /// Creates the row for [chapters] following [player].
  const AudioChaptersPanel({
    required this.chapters,
    required this.player,
    this.listenable,
    this.position,
    this.onSeek,
    this.onOpenList,
    super.key,
  });

  /// The chapters of the file or audiobook playing.
  final VideoChaptersController chapters;

  /// The player whose position picks the chapter and which the buttons seek.
  final MusicEngine player;

  /// Extra listenable to rebuild with (such as the player controller when
  /// tracking aggregate audiobook position across files).
  final Listenable? listenable;

  /// Current playback position; defaults to [player]'s local position.
  final ValueGetter<Duration>? position;

  /// Seeks to a chapter's start; defaults to [player]'s `seekTo`.
  final ValueChanged<Duration>? onSeek;

  /// Shows every chapter; null leaves the name doing nothing when tapped.
  final VoidCallback? onOpenList;

  @override
  Widget build(BuildContext context) {
    final sources = <Listenable>[chapters, player, ?listenable];
    return ListenableBuilder(
      listenable: Listenable.merge(sources),
      builder: (context, _) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: MusicChapterBar(
          key: const ValueKey('audio_player_chapter_bar'),
          chapters: chapters.chapters,
          position: position?.call() ?? player.value.position,
          onSeek: onSeek ?? player.seekTo,
          onOpenList: onOpenList,
        ),
      ),
    );
  }
}
