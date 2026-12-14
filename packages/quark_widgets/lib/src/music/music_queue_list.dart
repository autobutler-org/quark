import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';
import 'music_queue_list/music_queue_heading.dart';
import 'music_track_item.dart';
import 'track_list_tile.dart';

/// What a music player plays next: the track playing, the tracks queued by
/// hand ("Play next", "Add to queue"), then the rest of the list the track
/// was started from.
///
/// It lists what it is given and changes nothing. [onRemoveQueued] and
/// [onClearQueue] call back for the caller to change its queue; the tracks
/// in [upcoming] cannot be removed, only skipped. With nothing queued and
/// nothing upcoming it says so. It scrolls itself and sizes to its content,
/// so it fits a bottom sheet.
///
/// Key prefixes: `music_queue_now_playing` on the playing row,
/// `music_queue_queued_<index>` and `music_queue_remove_<index>` on each
/// queued row and its remove button, `music_queue_clear` on the clear
/// button, and `music_queue_upcoming_<index>` on each upcoming row. Each row
/// also carries [TrackListTile]'s `music_track_<path>`.
///
/// ```dart
/// MusicQueueList(
///   nowPlaying: current,
///   queued: queue.queued,
///   upcoming: queue.upcoming(),
///   onRemoveQueued: queue.removeQueued,
///   onClearQueue: queue.clearQueue,
/// );
/// ```
class MusicQueueList extends StatelessWidget {
  /// Lists [nowPlaying], then [queued], then [upcoming].
  const MusicQueueList({
    this.nowPlaying,
    this.queued = const [],
    this.upcoming = const [],
    this.coverBuilder,
    this.onRemoveQueued,
    this.onClearQueue,
    super.key,
  });

  /// The track playing, or null when nothing is.
  final MusicTrackItem? nowPlaying;

  /// The tracks queued by hand, in the order they will play.
  final List<MusicTrackItem> queued;

  /// The tracks after [queued], from the list playback started from.
  final List<MusicTrackItem> upcoming;

  /// Builds a track's cover art. Null shows the placeholder.
  final Widget Function(BuildContext context, MusicTrackItem track)?
  coverBuilder;

  /// Called with the index in [queued] of the track to take out. Null hides
  /// the remove buttons.
  final ValueChanged<int>? onRemoveQueued;

  /// Called to empty [queued]. Null hides the clear button.
  final VoidCallback? onClearQueue;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final coverBuilder = this.coverBuilder;
    final nowPlaying = this.nowPlaying;
    final onRemoveQueued = this.onRemoveQueued;
    final onClearQueue = this.onClearQueue;

    TrackListTile tile(MusicTrackItem track) => TrackListTile(
      item: track,
      coverBuilder: coverBuilder == null
          ? null
          : (context) => coverBuilder(context, track),
    );

    return ListView(
      shrinkWrap: true,
      padding: EdgeInsets.only(bottom: tokens.spacingMd),
      children: [
        if (nowPlaying != null) ...[
          const MusicQueueHeading(text: 'Now playing'),
          KeyedSubtree(
            key: const ValueKey('music_queue_now_playing'),
            child: tile(nowPlaying),
          ),
        ],
        if (queued.isNotEmpty) ...[
          MusicQueueHeading(
            text: 'Next in queue',
            action: onClearQueue == null
                ? null
                : TextButton(
                    key: const ValueKey('music_queue_clear'),
                    onPressed: onClearQueue,
                    child: const Text('Clear queue'),
                  ),
          ),
          for (var i = 0; i < queued.length; i++)
            Row(
              key: ValueKey('music_queue_queued_$i'),
              children: [
                Expanded(child: tile(queued[i])),
                if (onRemoveQueued != null)
                  IconButton(
                    key: ValueKey('music_queue_remove_$i'),
                    tooltip: 'Remove from queue',
                    icon: const Icon(QuarkIcons.remove_circle_outline),
                    onPressed: () => onRemoveQueued(i),
                  ),
              ],
            ),
        ],
        if (upcoming.isNotEmpty) ...[
          const MusicQueueHeading(text: 'Next up'),
          for (var i = 0; i < upcoming.length; i++)
            KeyedSubtree(
              key: ValueKey('music_queue_upcoming_$i'),
              child: tile(upcoming[i]),
            ),
        ],
        if (queued.isEmpty && upcoming.isEmpty)
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              'Nothing else to play.',
              textAlign: TextAlign.center,
              style: TextStyle(color: tokens.mutedForeground),
            ),
          ),
      ],
    );
  }
}
