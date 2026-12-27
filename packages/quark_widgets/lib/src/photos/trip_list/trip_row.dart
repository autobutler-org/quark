import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/trip_item.dart';
import '../../theme/quark_tokens.dart';

/// One trip in a [TripList]: its cover, title and subtitle, with a mark when
/// it is hidden. Tapping it calls [onOpen].
///
/// Key prefixes: `trip_<id>` on the row.
class TripRow extends StatelessWidget {
  /// Creates the row for [item].
  const TripRow({
    required this.item,
    required this.cover,
    required this.onOpen,
    super.key,
  });

  /// The trip.
  final TripItem item;

  /// The cover photo, built by the caller.
  final Widget cover;

  /// Called when the row is tapped.
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return InkWell(
      mouseCursor: WidgetStateMouseCursor.clickable,
      key: ValueKey('trip_${item.id}'),
      onTap: onOpen,
      borderRadius: BorderRadius.circular(tokens.radiusMd),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              child: SizedBox(width: 72, height: 72, child: cover),
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: item.hidden
                          ? tokens.mutedForeground
                          : tokens.foreground,
                    ),
                  ),
                  Text(
                    item.subtitle,
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            if (item.hidden)
              Tooltip(
                message: 'Hidden',
                child: Icon(
                  QuarkIcons.visibility_off,
                  size: 18,
                  color: tokens.mutedForeground,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
