import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/pull_to_dismiss.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A picture from a book on a page of its own: [QuarkBookPictureViewer] over
/// [picture], in the reader's colors.
///
/// A swipe down closes it, as it does a photo (#5730), unless the picture is
/// zoomed in, when every drag pans it.
class BookPicturePage extends StatefulWidget {
  /// The picture, undimmed.
  final Widget picture;

  /// The picture's description from the book; empty shows none.
  final String caption;

  /// Creates the page for [picture].
  const BookPicturePage({required this.picture, this.caption = '', super.key});

  @override
  State<BookPicturePage> createState() => _BookPicturePageState();
}

class _BookPicturePageState extends State<BookPicturePage> {
  bool _zoomedIn = false;

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: PullToDismiss(
      onSwipeDown: _zoomedIn ? null : _close,
      child: QuarkBookPictureViewer(
        caption: widget.caption,
        onClose: _close,
        onZoomedInChanged: (zoomedIn) => setState(() => _zoomedIn = zoomedIn),
        child: widget.picture,
      ),
    ),
  );
}
