import 'package:material_ui/material_ui.dart';

import '../../models/look_back_year.dart';
import '../../models/photo_item.dart';
import '../../theme/quark_tokens.dart';
import 'look_back_tile.dart';

/// One year of a `LookBackStrip`: its label over its photos in a row.
class LookBackYearGroup extends StatelessWidget {
  /// Creates the group for [year].
  const LookBackYearGroup({
    required this.year,
    required this.labelHeight,
    required this.thumbnailSize,
    required this.thumbnailBuilder,
    required this.onOpen,
    this.onDismiss,
    super.key,
  });

  /// The year drawn.
  final LookBackYear year;

  /// The height the label line takes.
  final double labelHeight;

  /// The side of each square thumbnail.
  final double thumbnailSize;

  /// Draws one photo's thumbnail.
  final Widget Function(BuildContext context, PhotoItem photo) thumbnailBuilder;

  /// Called with the photo tapped.
  final ValueChanged<PhotoItem> onOpen;

  /// Called with the photo dismissed; null leaves the close buttons off.
  final ValueChanged<PhotoItem>? onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final dismiss = onDismiss;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: labelHeight,
          child: Text(
            year.label,
            style: Theme.of(
              context,
            ).textTheme.labelMedium?.copyWith(color: tokens.mutedForeground),
            maxLines: 1,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, photo) in year.photos.indexed) ...[
              if (i > 0) SizedBox(width: tokens.spacingXs),
              LookBackTile(
                photo: photo,
                size: thumbnailSize,
                thumbnail: thumbnailBuilder(context, photo),
                onOpen: () => onOpen(photo),
                onDismiss: dismiss == null ? null : () => dismiss(photo),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
