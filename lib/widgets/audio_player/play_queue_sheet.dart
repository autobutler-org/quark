import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The audio player's queue sheet (#2983): [queue]'s track playing, the
/// tracks queued by hand and what plays after them, as a [MusicQueueList]
/// that follows the queue while it is open. Removing and clearing change
/// [queue] directly.
class PlayQueueSheet extends StatelessWidget {
  /// Shows [queue].
  const PlayQueueSheet({required this.queue, super.key});

  /// The queue to show and change.
  final PlayQueueController queue;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: queue,
    builder: (context, _) {
      final current = queue.current;
      return MusicQueueList(
        nowPlaying: current == null ? null : musicTrackItem(current),
        queued: queue.queued.map(musicTrackItem).toList(),
        upcoming: queue.upcoming().map(musicTrackItem).toList(),
        coverBuilder: (context, track) =>
            MusicCover(path: track.path, serial: track.serial),
        onRemoveQueued: queue.removeQueued,
        onClearQueue: queue.clearQueue,
      );
    },
  );
}
