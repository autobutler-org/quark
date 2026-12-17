import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import 'presentation_thumbnail_tile.dart';

/// The vertical strip of slide thumbnails beside the stage on wide windows.
class PresentationThumbnailStrip extends StatelessWidget {
  /// Creates a strip listing [slideCount] thumbnails.
  const PresentationThumbnailStrip({
    required this.slideCount,
    required this.currentIndex,
    required this.slideAspectRatio,
    required this.thumbnailBuilder,
    this.onSelectSlide,
    super.key,
  });

  /// Fixed width of the side strip on wide windows.
  static const double width = 196;

  /// Total number of slides.
  final int slideCount;

  /// The 0-based index of the slide currently shown.
  final int currentIndex;

  /// Width divided by height of each slide.
  final double slideAspectRatio;

  /// Builds the thumbnail for slide `index`.
  final IndexedWidgetBuilder thumbnailBuilder;

  /// Called with the tapped slide's 0-based index.
  final ValueChanged<int>? onSelectSlide;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Container(
      key: const ValueKey('presentation_thumbnail_strip'),
      width: width,
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(right: BorderSide(color: tokens.border)),
      ),
      child: ListView.builder(
        padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
        itemCount: slideCount,
        itemBuilder: (context, index) => PresentationThumbnailTile(
          key: ValueKey('presentation_thumb_$index'),
          number: index + 1,
          aspectRatio: slideAspectRatio,
          selected: index == currentIndex,
          onTap: onSelectSlide == null ? null : () => onSelectSlide!(index),
          child: thumbnailBuilder(context, index),
        ),
      ),
    );
  }
}
