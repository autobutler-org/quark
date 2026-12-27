import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../layout/quark_zoom_view.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_picture_viewer/book_picture_caption.dart';

/// A full-screen zoomable view of a picture from a book (#4877).
///
/// [child] sits inside a [QuarkZoomView], so the reader can pinch or scroll to
/// zoom and drag around, and double-tap to zoom in or reset. When [caption] is non-empty, the book's alt text shows
/// in a scrollable strip along the bottom. The close button and Escape call
/// [onClose].
///
/// The viewer never dims [child]: a caller that dims inline pictures on a dark
/// page passes the undimmed picture widget here.
///
/// Key prefixes: `book_picture_viewer` on the viewer, `book_picture_close` on
/// the close button, `book_picture_interactive` on the [QuarkZoomView],
/// and `book_picture_caption` on the caption strip when [caption] is shown.
///
/// ```dart
/// QuarkBookPictureViewer(
///   caption: image.alt,
///   onClose: () => Navigator.of(context).pop(),
///   child: BookReaderPicture(image: image, filePath: path),
/// );
/// ```
class QuarkBookPictureViewer extends StatelessWidget {
  /// Creates a full-screen zoomable viewer around [child].
  const QuarkBookPictureViewer({
    required this.child,
    required this.onClose,
    this.caption = '',
    this.minScale = 1.0,
    this.maxScale = 5.0,
    this.onZoomedInChanged,
    super.key,
  }) : assert(minScale > 0, 'minScale must be positive'),
       assert(maxScale >= minScale, 'maxScale cannot be below minScale');

  /// The zoom magnification a double-tap toggles to.
  static const double doubleTapScale = QuarkZoomView.doubleTapScale;

  /// The most of the viewport's height a long caption may take before
  /// scrolling.
  static const double maxCaptionHeightFactor = 0.25;

  /// The picture to display and zoom.
  final Widget child;

  /// The picture's description from the book (its alt text); empty omits the
  /// caption strip.
  final String caption;

  /// Called when Close is tapped or Escape is pressed.
  final VoidCallback onClose;

  /// The smallest zoom scale allowed.
  final double minScale;

  /// The largest zoom scale allowed.
  final double maxScale;

  /// Called when the picture becomes zoomed in, and when it stops being, for a
  /// caller that closes the viewer on a swipe down while it is not.
  final ValueChanged<bool>? onZoomedInChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final caption = this.caption.trim();
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: Focus(
        autofocus: true,
        child: ColoredBox(
          key: const ValueKey('book_picture_viewer'),
          color: tokens.background,
          child: Material(
            type: MaterialType.transparency,
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final maxCaptionHeight = constraints.maxHeight.isFinite
                      ? constraints.maxHeight *
                            QuarkBookPictureViewer.maxCaptionHeightFactor
                      : 160.0;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.all(tokens.spacingSm),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: QuarkBarIconButton(
                            key: const ValueKey('book_picture_close'),
                            icon: QuarkIcons.close,
                            tooltip: 'Close',
                            onPressed: onClose,
                          ),
                        ),
                      ),
                      Expanded(
                        child: QuarkZoomView(
                          key: const ValueKey('book_picture_interactive'),
                          minScale: minScale,
                          maxScale: maxScale,
                          onZoomedInChanged: onZoomedInChanged,
                          child: Center(child: child),
                        ),
                      ),
                      if (caption.isNotEmpty)
                        BookPictureCaption(
                          caption: caption,
                          maxHeight: maxCaptionHeight,
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
