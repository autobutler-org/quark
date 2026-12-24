import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/widgets/music/add_to_playlist_dialog.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// An album's track list that groups consecutive tracks sharing a classical
/// `workKey` under a [ClassicalWorkGroupHeader] while keeping non-classical
/// tracks unchanged (#2995).
class ClassicalAlbumTrackList extends StatelessWidget {
  /// Lists [tracks] on an album, grouping classical works when present.
  const ClassicalAlbumTrackList({
    required this.tracks,
    required this.onTrackTap,
    required this.onPlayWork,
    required this.onOpenWork,
    this.onEditInfo,
    this.queue,
    super.key,
  });

  /// The album's tracks in disc/track order.
  final List<MusicTrack> tracks;

  /// Called when an individual track or movement is tapped.
  final ValueChanged<MusicTrack> onTrackTap;

  /// Called when **Play work** is tapped on a work header, with that work's
  /// ordered movement tracks and title.
  final void Function(List<MusicTrack> movements, String workTitle) onPlayWork;

  /// Called with a work's `workKey` when its header title is tapped.
  final ValueChanged<String> onOpenWork;

  /// Called when "Edit info" is picked from a track menu.
  final ValueChanged<MusicTrack>? onEditInfo;

  /// Optional play queue for menu actions.
  final PlayQueueController? queue;

  @override
  Widget build(BuildContext context) {
    final hasWorks = tracks.any((t) => t.workKey.isNotEmpty);
    if (!hasWorks) {
      return MusicTrackList(
        tracks: tracks,
        onTap: onTrackTap,
        onEditInfo: onEditInfo,
        queue: queue,
      );
    }

    final resolvedQueue = queue ?? PlayQueueController.instance;
    final onEdit = onEditInfo;
    void queued(String message) => ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));

    final rows = <Widget>[];
    var i = 0;
    while (i < tracks.length) {
      final first = tracks[i];
      if (first.workKey.isEmpty) {
        final disabledReason = onEdit == null
            ? null
            : audioTagEditDisabledReason(first.relPath);
        rows.add(
          TrackListTile(
            item: musicTrackItem(first),
            coverBuilder: first.hasCover
                ? MusicCover.builder(first.relPath, first.serial)
                : null,
            onTap: (_) => onTrackTap(first),
            onPlayNext: (_) {
              resolvedQueue.playNext(first);
              queued('${first.title} plays next');
            },
            onAddToQueue: (_) {
              resolvedQueue.addToQueue(first);
              queued('Added ${first.title} to the queue');
            },
            onAddToPlaylist: (_) => showAddTrackToPlaylist(context, first),
            onEditInfo: onEdit != null && disabledReason == null
                ? (_) => onEdit(first)
                : null,
            editInfoDisabledReason: disabledReason,
          ),
        );
        rows.add(const Divider(height: 1));
        i++;
        continue;
      }

      final workKey = first.workKey;
      final group = <MusicTrack>[];
      while (i < tracks.length && tracks[i].workKey == workKey) {
        group.add(tracks[i]);
        i++;
      }
      final workTitle = first.workTitle.isNotEmpty
          ? first.workTitle
          : first.album;
      rows.add(
        ClassicalWorkGroupHeader(
          workKey: workKey,
          title: workTitle,
          composer: first.composer,
          onPlayWork: () => onPlayWork(group, workTitle),
          onOpenWork: () => onOpenWork(workKey),
        ),
      );
      for (var m = 0; m < group.length; m++) {
        if (m > 0) rows.add(const Divider(height: 1));
        final track = group[m];
        final disabledReason = onEdit == null
            ? null
            : audioTagEditDisabledReason(track.relPath);
        final displayTitle = track.movementName.isNotEmpty
            ? track.movementName
            : track.title;
        rows.add(
          TrackListTile(
            item: MusicTrackItem(
              path: track.relPath,
              serial: track.serial,
              title: displayTitle,
              artist: track.artist,
              album: track.album,
              duration: track.durationMs > 0
                  ? Duration(milliseconds: track.durationMs)
                  : null,
            ),
            coverBuilder: track.hasCover
                ? MusicCover.builder(track.relPath, track.serial)
                : null,
            onTap: (_) => onTrackTap(track),
            onPlayNext: (_) {
              resolvedQueue.playNext(track);
              queued('$displayTitle plays next');
            },
            onAddToQueue: (_) {
              resolvedQueue.addToQueue(track);
              queued('Added $displayTitle to the queue');
            },
            onAddToPlaylist: (_) => showAddTrackToPlaylist(context, track),
            onEditInfo: onEdit != null && disabledReason == null
                ? (_) => onEdit(track)
                : null,
            editInfoDisabledReason: disabledReason,
          ),
        );
      }
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: rows,
    );
  }
}
