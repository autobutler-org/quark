import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The alt-text caption strip at the bottom of `QuarkBookPictureViewer`.
///
/// Bounded to [maxHeight] so even a long description scrolls cleanly rather
/// than crowding the picture on a narrow viewport.
class BookPictureCaption extends StatelessWidget {
  /// Creates the caption strip reading [caption].
  const BookPictureCaption({
    required this.caption,
    required this.maxHeight,
    super.key,
  });

  /// The picture's description from the book.
  final String caption;

  /// The tallest the caption strip may grow before scrolling.
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    return DecoratedBox(
      key: const ValueKey('book_picture_caption'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: SelectionArea(
            child: Text(
              caption,
              style: textTheme.bodyMedium?.copyWith(color: tokens.foreground),
            ),
          ),
        ),
      ),
    );
  }
}
