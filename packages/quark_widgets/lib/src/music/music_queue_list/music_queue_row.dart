import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';
import '../music_track_item.dart';
import '../track_list_tile.dart';

/// One song row inside [MusicQueueList], optionally supporting tap-to-jump, a
/// drag handle for reordering, a button to move an upcoming song into "Next in
/// queue", and a remove button (#3000).
class MusicQueueRow extends StatelessWidget {
  /// Creates a queue row for [track].
  const MusicQueueRow({
    required this.track,
    this.coverBuilder,
    this.onTap,
    this.dragIndex,
    this.dragKey,
    this.onPromote,
    this.promoteKey,
    this.onRemove,
    this.removeKey,
    this.removeTooltip = 'Remove from queue',
    super.key,
  });

  /// The song metadata to display.
  final MusicTrackItem track;

  /// Builds cover art for [track]. Null shows the placeholder.
  final Widget Function(BuildContext context, MusicTrackItem track)?
  coverBuilder;

  /// Called when the row is tapped. Null leaves the row inert.
  final VoidCallback? onTap;

  /// Index passed to [ReorderableDragStartListener] when non-null.
  final int? dragIndex;

  /// Key for the drag handle.
  final Key? dragKey;

  /// Called to move an upcoming song into "Next in queue". Null hides the
  /// button.
  final VoidCallback? onPromote;

  /// Key for the promote button.
  final Key? promoteKey;

  /// Called to remove this row. Null hides the remove button.
  final VoidCallback? onRemove;

  /// Key for the remove button.
  final Key? removeKey;

  /// Tooltip for the remove button.
  final String removeTooltip;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final cover = coverBuilder;
    final dragIdx = dragIndex;
    final promote = onPromote;
    final remove = onRemove;
    final tap = onTap;

    return Row(
      children: [
        if (dragIdx != null)
          ReorderableDragStartListener(
            key: dragKey,
            index: dragIdx,
            child: Tooltip(
              message: 'Drag to reorder',
              child: Padding(
                padding: EdgeInsets.only(left: tokens.spacingSm),
                child: SizedBox(
                  width: 32,
                  height: kMinInteractiveDimension,
                  child: Icon(
                    QuarkIcons.custom_order,
                    size: 20,
                    color: tokens.mutedForeground,
                  ),
                ),
              ),
            ),
          ),
        Expanded(
          child: TrackListTile(
            item: track,
            coverBuilder: cover == null ? null : (ctx) => cover(ctx, track),
            onTap: tap == null ? null : (_) => tap(),
          ),
        ),
        if (promote != null)
          IconButton(
            key: promoteKey,
            tooltip: 'Move to Next in queue',
            icon: const Icon(QuarkIcons.queue_play_next),
            onPressed: promote,
          ),
        if (remove != null)
          IconButton(
            key: removeKey,
            tooltip: removeTooltip,
            icon: const Icon(QuarkIcons.remove_circle_outline),
            onPressed: remove,
          ),
      ],
    );
  }
}
