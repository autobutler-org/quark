import 'package:material_ui/material_ui.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Displays the signed-in user's **Recently played** and **Most played**
/// horizontal strips above the Music page's song list (#3284).
class MusicHistorySections extends StatelessWidget {
  /// Renders non-empty history sections and calls [onTrackTap] with the tapped
  /// track and its section queue.
  const MusicHistorySections({
    required this.recentlyPlayed,
    required this.mostPlayed,
    required this.onTrackTap,
    super.key,
  });

  /// Entries ordered most recently played first.
  final List<MusicHistoryEntry> recentlyPlayed;

  /// Entries ordered most played first.
  final List<MusicHistoryEntry> mostPlayed;

  /// Called with the tapped track and the queue of tracks in that section.
  final void Function(MusicTrack track, List<MusicTrack> queue) onTrackTap;

  static String _trackId(MusicTrackItem track) =>
      track.serial.isEmpty ? track.path : '${track.serial}:${track.path}';

  @override
  Widget build(BuildContext context) {
    if (recentlyPlayed.isEmpty && mostPlayed.isEmpty) {
      return const SizedBox.shrink();
    }
    final sections = [
      (
        title: 'Recently played',
        icon: QuarkIcons.history,
        keyPrefix: 'music_recent',
        entries: recentlyPlayed,
        showPlayCount: false,
      ),
      (
        title: 'Most played',
        icon: QuarkIcons.play_arrow,
        keyPrefix: 'music_most',
        entries: mostPlayed,
        showPlayCount: true,
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final section in sections)
          if (section.entries.isNotEmpty)
            MusicHistoryRow(
              title: section.title,
              icon: section.icon,
              keyPrefix: section.keyPrefix,
              showPlayCount: section.showPlayCount,
              items: [
                for (final entry in section.entries)
                  MusicHistoryItem(
                    track: musicTrackItem(entry.track),
                    playCount: entry.playCount,
                  ),
              ],
              coverBuilder: (item) {
                for (final entry in section.entries) {
                  if (entry.track.hasCover &&
                      entry.track.relPath == item.path &&
                      entry.track.serial == item.serial) {
                    return MusicCover.builder(item.path, item.serial);
                  }
                }
                return null;
              },
              onTap: (item) {
                final queue = [
                  for (final entry in section.entries) entry.track,
                ];
                for (final track in queue) {
                  final id = track.serial.isEmpty
                      ? track.relPath
                      : '${track.serial}:${track.relPath}';
                  if (id == _trackId(item.track)) {
                    onTrackTap(track, queue);
                    return;
                  }
                }
              },
            ),
      ],
    );
  }
}
