import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';
import '../../theme/reduce_motion.dart';
import '../music_track_item.dart';
import 'music_queue_row.dart';

/// Collapsible "Played earlier" section above "Now playing" in [MusicQueueList]
/// (#3000). Honors [reduceMotionOf] by toggling instantly when reduced motion
/// is requested.
class MusicQueueHistorySection extends StatelessWidget {
  /// Creates a collapsible history section for [tracks] (most recent first).
  const MusicQueueHistorySection({
    required this.tracks,
    required this.expanded,
    this.onToggle,
    this.onTapTrack,
    this.coverBuilder,
    super.key,
  });

  /// Recently played tracks in this session, most recent first.
  final List<MusicTrackItem> tracks;

  /// Whether the track rows are currently visible.
  final bool expanded;

  /// Called when the section header is pressed to expand or collapse.
  final VoidCallback? onToggle;

  /// Called with the index in [tracks] when a previously played track is
  /// tapped to replay it.
  final ValueChanged<int>? onTapTrack;

  /// Builds cover art for a track.
  final Widget Function(BuildContext context, MusicTrackItem track)?
  coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final reducedMotion = reduceMotionOf(context);
    final duration = reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 200);
    final label = 'Played earlier (${tracks.length})';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: const ValueKey('music_queue_history_toggle'),
          contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
          minTileHeight: kMinInteractiveDimension,
          leading: Icon(
            QuarkIcons.history,
            size: 20,
            color: tokens.mutedForeground,
          ),
          title: Text(label, style: Theme.of(context).textTheme.titleSmall),
          trailing: Icon(
            expanded ? QuarkIcons.expand_less : QuarkIcons.expand_more,
            color: tokens.mutedForeground,
          ),
          onTap: onToggle,
        ),
        AnimatedCrossFade(
          duration: duration,
          crossFadeState: expanded
              ? CrossFadeState.showSecond
              : CrossFadeState.showFirst,
          firstChild: const SizedBox.shrink(),
          secondChild: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < tracks.length; i++)
                MusicQueueRow(
                  key: ValueKey('music_queue_history_$i'),
                  track: tracks[i],
                  coverBuilder: coverBuilder,
                  onTap: onTapTrack == null ? null : () => onTapTrack!(i),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}
