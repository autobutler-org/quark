import 'package:material_ui/material_ui.dart';

import '../../models/photo_item.dart';
import '../../theme/quark_tokens.dart';

/// One square thumbnail in the calendar event photo strip, read out by the
/// photo's name and opened with a tap.
class EventPhotoTile extends StatelessWidget {
  /// Creates the tile for [photo].
  const EventPhotoTile({
    required this.photo,
    required this.size,
    required this.thumbnailBuilder,
    required this.onOpen,
    super.key,
  });

  /// The photo shown.
  final PhotoItem photo;

  /// The side of the square, in logical pixels.
  final double size;

  /// Draws the photo's thumbnail, filling the square.
  final Widget Function(BuildContext context, PhotoItem photo) thumbnailBuilder;

  /// Called with [photo] when the tile is tapped.
  final ValueChanged<PhotoItem> onOpen;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(QuarkTokens.of(context).radiusSm);
    return Semantics(
      button: true,
      label: photo.name,
      child: SizedBox.square(
        dimension: size,
        child: ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              onTap: () => onOpen(photo),
              child: ExcludeSemantics(child: thumbnailBuilder(context, photo)),
            ),
          ),
        ),
      ),
    );
  }
}
