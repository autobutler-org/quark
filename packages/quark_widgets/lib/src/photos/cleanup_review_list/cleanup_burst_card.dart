import 'package:material_ui/material_ui.dart';

import '../../models/cleanup_burst_set.dart';
import '../../models/duplicate_photo_item.dart';
import '../../theme/quark_tokens.dart';
import '../duplicate_group_list/duplicate_photo_tile.dart';

/// One burst in a `CleanupReviewList`: how many frames it holds and how many
/// are kept, and every frame as a `DuplicatePhotoTile` marked Keep or
/// Delete.
///
/// A burst always keeps at least one frame, so once every other frame is
/// marked the last kept one cannot be tapped.
///
/// Key prefix: `cleanup_burst_<id>` on the card; each frame carries the
/// tile's `duplicate_photo_<id>`.
///
/// ```dart
/// CleanupBurstCard(
///   burst: burst,
///   selectedIds: selected,
///   thumbnailBuilder: thumbnailFor,
///   onToggle: toggle,
/// );
/// ```
class CleanupBurstCard extends StatelessWidget {
  /// Creates the card.
  const CleanupBurstCard({
    required this.burst,
    required this.selectedIds,
    required this.thumbnailBuilder,
    required this.onToggle,
    super.key,
  });

  /// The burst.
  final CleanupBurstSet burst;

  /// The ids marked for deletion, across the whole review.
  final Set<String> selectedIds;

  /// Builds a frame's thumbnail.
  final Widget Function(BuildContext context, DuplicatePhotoItem frame)
  thumbnailBuilder;

  /// Called with the id of a frame that was tapped.
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final total = burst.frames.length;
    final kept = burst.frames.where((f) => !selectedIds.contains(f.id)).length;

    return Card(
      key: ValueKey('cleanup_burst_${burst.id}'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Burst · $total photos · keeping $kept',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: tokens.foreground,
              ),
            ),
            Text(
              'Tap the ones to delete. At least one is always kept.',
              style: TextStyle(fontSize: 12, color: tokens.mutedForeground),
            ),
            SizedBox(height: tokens.spacingSm),
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                for (final frame in burst.frames)
                  DuplicatePhotoTile(
                    photo: frame,
                    isSelected: selectedIds.contains(frame.id),
                    thumbnailBuilder: thumbnailBuilder,
                    onTap: !selectedIds.contains(frame.id) && kept <= 1
                        ? null
                        : () => onToggle(frame.id),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
