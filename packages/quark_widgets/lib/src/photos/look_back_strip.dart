import 'package:material_ui/material_ui.dart';

import '../models/look_back_year.dart';
import '../models/photo_item.dart';
import '../theme/quark_tokens.dart';
import 'look_back_strip/look_back_year_group.dart';

/// A row at the top of Photos looking back at the photos taken on this
/// calendar day, and in this week, in earlier years: a heading, then each
/// year, the most recent first, labeled "1 year ago", "3 years ago", with its
/// photos side by side. The row scrolls sideways, so it keeps one height on
/// any screen.
///
/// The years are the caller's, chosen by date alone. Tapping a photo calls
/// [onOpen]; each photo's close button calls [onDismiss], and the caller
/// drops it from [years]. The strip never decides whether it shows: a caller
/// with nothing to look back at, or whose user turned it off, leaves it out.
///
/// Keys: `look_back_strip` on the strip, `look_back_year_<yearsAgo>` on each
/// year, `look_back_photo_<id>` on each photo and `look_back_dismiss_<id>` on
/// its close button.
///
/// ```dart
/// LookBackStrip(
///   years: lookBack.years,
///   thumbnailBuilder: (context, photo) => Image.network(urlFor(photo)),
///   onOpen: openPhoto,
///   onDismiss: lookBack.dismiss,
/// )
/// ```
class LookBackStrip extends StatelessWidget {
  /// Creates the strip over [years].
  const LookBackStrip({
    required this.years,
    required this.thumbnailBuilder,
    required this.onOpen,
    this.onDismiss,
    this.thumbnailSize = 112,
    super.key,
  });

  /// The earlier years to show, the most recent first. Empty draws only the
  /// heading.
  final List<LookBackYear> years;

  /// Draws one photo's thumbnail, filling a [thumbnailSize] square.
  final Widget Function(BuildContext context, PhotoItem photo) thumbnailBuilder;

  /// Called with the photo tapped.
  final ValueChanged<PhotoItem> onOpen;

  /// Called with the photo whose close button was tapped. Null leaves the
  /// close buttons off.
  final ValueChanged<PhotoItem>? onDismiss;

  /// The side of each square thumbnail, in logical pixels.
  final double thumbnailSize;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final labelHeight = (textTheme.labelMedium?.fontSize ?? 12) * 1.6;
    return Padding(
      key: const ValueKey('look_back_strip'),
      padding: EdgeInsets.only(top: tokens.spacingSm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
            child: Text(
              'Looking back',
              style: textTheme.titleSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
            child: Text(
              'Photos taken around this day in earlier years.',
              style: textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(height: tokens.spacingSm),
          SizedBox(
            height: labelHeight + tokens.spacingXs + thumbnailSize,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
              itemCount: years.length,
              separatorBuilder: (context, _) =>
                  SizedBox(width: tokens.spacingLg),
              itemBuilder: (context, i) => LookBackYearGroup(
                key: ValueKey('look_back_year_${years[i].yearsAgo}'),
                year: years[i],
                labelHeight: labelHeight,
                thumbnailSize: thumbnailSize,
                thumbnailBuilder: thumbnailBuilder,
                onOpen: onOpen,
                onDismiss: onDismiss,
              ),
            ),
          ),
          SizedBox(height: tokens.spacingSm),
        ],
      ),
    );
  }
}
