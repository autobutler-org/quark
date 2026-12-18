import 'package:material_ui/material_ui.dart';

import '../../models/book_locator.dart';
import '../quark_book_tap_region.dart';

/// One block's place in a `QuarkBookView`: its margins, the gap after it, and
/// the locator the view reads back to know what is at the top of the screen.
///
/// The frame spans the full width and every pixel of the gap after the
/// block, so any point on the page belongs to exactly one block.
class BookBlockFrame extends StatelessWidget {
  /// Creates the frame for the block at [locator].
  const BookBlockFrame({
    required this.locator,
    required this.maxWidth,
    required this.sideMargin,
    required this.child,
    this.topGap = 0,
    this.bottomGap = 0,
    this.onTap,
    super.key,
  });

  /// The chapter and block this frame holds; its offset is always 0.
  final BookLocator locator;

  /// The widest the text column grows, margins excluded.
  final double maxWidth;

  /// The space on each side of the text column.
  final double sideMargin;

  /// The space above the block, such as the gap before a chapter.
  final double topGap;

  /// The space below the block.
  final double bottomGap;

  /// Called when the block is tapped; null leaves it to its own parts.
  final VoidCallback? onTap;

  /// The drawn block.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final onTap = this.onTap;
    final framed = MetaData(
      metaData: locator,
      behavior: HitTestBehavior.translucent,
      child: Padding(
        padding: EdgeInsets.only(top: topGap, bottom: bottomGap),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth + sideMargin * 2),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: sideMargin),
              child: onTap == null
                  ? child
                  : QuarkBookTapRegion.ignore(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(onTap: onTap, child: child),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
    return onTap == null
        ? Semantics(container: true, child: framed)
        : MergeSemantics(child: framed);
  }
}
