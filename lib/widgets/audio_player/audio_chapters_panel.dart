import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// The audio player's chapter row: [chapters]' chapter playing at
/// [player]'s position in a `MusicChapterBar`, whose buttons seek [player]
/// to the chapter before or after. Tapping the chapter's name calls
/// [onOpenList]. It draws nothing until the chapters have loaded, or when
/// there are none.
class AudioChaptersPanel extends StatelessWidget {
  /// Creates the row for [chapters] following [player].
  const AudioChaptersPanel({
    required this.chapters,
    required this.player,
    this.onOpenList,
    super.key,
  });

  /// The chapters of the file playing.
  final VideoChaptersController chapters;

  /// The player whose position picks the chapter and which the buttons seek.
  final VideoPlayerController player;

  /// Shows every chapter; null leaves the name doing nothing when tapped.
  final VoidCallback? onOpenList;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([chapters, player]),
      builder: (context, _) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: MusicChapterBar(
          key: const ValueKey('audio_player_chapter_bar'),
          chapters: chapters.chapters,
          position: player.value.position,
          onSeek: player.seekTo,
          onOpenList: onOpenList,
        ),
      ),
    );
  }
}
