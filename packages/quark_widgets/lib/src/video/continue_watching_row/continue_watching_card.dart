import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../jobs/job_list/upload_row.dart' show formatRemaining;
import '../../models/continue_watching_item.dart';
import '../../photos/video_badge.dart';
import '../../theme/quark_tokens.dart';

/// One card of a `ContinueWatchingRow`: a play glyph, the video's title and
/// subtitle, a bar showing how far in it is, and how much is left.
///
/// A fixed width so the row's cards line up, at least 48dp tall so it is a
/// target a finger can hit, and one button to a screen reader, named after the
/// video and how much is left.
///
/// Key prefix: `continue_watching_<id>`.
class ContinueWatchingCard extends StatelessWidget {
  /// Creates the card for [item], opened with [onTap].
  const ContinueWatchingCard({
    required this.item,
    required this.onTap,
    super.key,
  });

  /// The video the card shows.
  final ContinueWatchingItem item;

  /// Opens the video.
  final VoidCallback onTap;

  /// The width of every card in the row.
  static const double width = 220;

  /// `About 12 min left` when the length is known, `Stopped at 3:04` when it
  /// is not.
  static String remainingLabel(ContinueWatchingItem item) =>
      item.duration > Duration.zero
      ? formatRemaining(item.duration - item.position)
      : 'Stopped at ${VideoBadge.format(item.position)}';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final remaining = remainingLabel(item);
    final progress = item.progress;
    return SizedBox(
      width: width,
      child: Semantics(
        button: true,
        label: '${item.title}, $remaining',
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          color: colorScheme.surfaceContainerHighest,
          shape: RoundedRectangleBorder(
            side: BorderSide(color: colorScheme.outline),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('continue_watching_${item.id}'),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingSm),
                child: Row(
                  spacing: tokens.spacingSm,
                  children: [
                    Icon(
                      QuarkIcons.play_arrow,
                      size: 28,
                      color: tokens.primary,
                    ),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          if (item.subtitle.isNotEmpty)
                            Text(
                              item.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: tokens.mutedForeground,
                              ),
                            ),
                          if (progress != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: LinearProgressIndicator(
                                value: progress,
                                minHeight: 3,
                                color: tokens.primary,
                                backgroundColor: colorScheme.outline,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          Text(
                            remaining,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: tokens.mutedForeground,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
