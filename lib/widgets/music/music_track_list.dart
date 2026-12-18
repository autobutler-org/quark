import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/music/add_to_playlist_dialog.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// [track] as the package's music widgets draw it.
MusicTrackItem musicTrackItem(MusicTrack track) => MusicTrackItem(
  path: track.relPath,
  serial: track.serial,
  title: track.title,
  artist: track.artist,
  album: track.album,
  duration: track.durationMs > 0
      ? Duration(milliseconds: track.durationMs)
      : null,
);

/// A scrolling list of songs, one [TrackListTile] each, with [header] above
/// them. Always scrollable, so a phone can pull a short list to refresh.
///
/// Each row's menu offers "Play next", "Add to queue", "Add to playlist", and
/// (when [onEditInfo] is set) "Edit info", which change [queue], add the track
/// to a user playlist, or open its metadata editor (#2983, #4371, #5067).
///
/// Key prefixes: `music_track_<path>` on each row, and
/// `music_track_menu_<path>`, `music_track_play_next_<path>`,
/// `music_track_add_to_queue_<path>`, `music_track_add_to_playlist_<path>`,
/// and `music_track_edit_info_<path>` on its menu, from [TrackListTile].
class MusicTrackList extends StatelessWidget {
  /// Lists [tracks] in order.
  const MusicTrackList({
    required this.tracks,
    required this.onTap,
    this.onEditInfo,
    this.header,
    this.queue,
    this.onAddToPlaylist,
    super.key,
  });

  /// The songs to list.
  final List<MusicTrack> tracks;

  /// Called with the song tapped.
  final ValueChanged<MusicTrack> onTap;

  /// Called with the song chosen for "Edit info". When set, unsupported audio
  /// formats still show "Edit info" disabled with a tooltip explaining why.
  final ValueChanged<MusicTrack>? onEditInfo;

  /// Drawn above the first song, such as the genre filter.
  final Widget? header;

  /// The play queue the menu adds to; the app's own when null.
  final PlayQueueController? queue;

  /// Called with the song chosen for "Add to playlist". When null, opens
  /// [showAddTrackToPlaylist] directly.
  final ValueChanged<MusicTrack>? onAddToPlaylist;

  @override
  Widget build(BuildContext context) {
    final header = this.header;
    final queue = this.queue ?? PlayQueueController.instance;
    void queued(String message) => ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
    final offset = header == null ? 0 : 1;
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: tracks.length + offset,
      separatorBuilder: (_, i) =>
          i < offset ? const SizedBox.shrink() : const Divider(height: 1),
      itemBuilder: (context, i) {
        if (i < offset) return header!;
        final track = tracks[i - offset];
        final onEditInfo = this.onEditInfo;
        final disabledReason = onEditInfo == null
            ? null
            : audioTagEditDisabledReason(track.relPath);
        return TrackListTile(
          item: musicTrackItem(track),
          coverBuilder: track.hasCover
              ? MusicCover.builder(track.relPath, track.serial)
              : null,
          onTap: (_) => onTap(track),
          onPlayNext: (_) {
            queue.playNext(track);
            queued('${track.title} plays next');
          },
          onAddToQueue: (_) {
            queue.addToQueue(track);
            queued('Added ${track.title} to the queue');
          },
          onAddToPlaylist: (_) {
            final handler = onAddToPlaylist;
            if (handler != null) {
              handler(track);
            } else {
              showAddTrackToPlaylist(context, track);
            }
          },
          onEditInfo: onEditInfo != null && disabledReason == null
              ? (_) => onEditInfo(track)
              : null,
          editInfoDisabledReason: disabledReason,
        );
      },
    );
  }
}
