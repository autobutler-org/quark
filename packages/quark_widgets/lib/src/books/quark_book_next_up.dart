import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_cover.dart';

/// What a reader sees after the last page of a book that has a next one in
/// its series: "The end", then the next book's cover and one button,
/// **Next: <title>**, that opens it.
///
/// It sits centered in a column no wider than [maxWidth], so it reads the
/// same at the end of a phone's page and a wide one. The cover image comes
/// from [coverBuilder], asked only when [BookItem.hasCover]. Nothing
/// animates, so reduced motion needs nothing here.
///
/// Key prefix: `book_next_<id>` on the button, for the next book's id.
///
/// ```dart
/// QuarkBookNextUp(
///   next: BookItem(id: 'b2', title: 'The Two Towers'),
///   series: 'The Lord of the Rings',
///   onOpen: openBook,
/// );
/// ```
class QuarkBookNextUp extends StatelessWidget {
  /// Offers [next], calling [onOpen] with it when the button is tapped.
  const QuarkBookNextUp({
    required this.next,
    required this.onOpen,
    this.series = '',
    this.coverBuilder,
    this.showHeading = true,
    super.key,
  });

  /// The widest the block grows.
  static const double maxWidth = 360;

  /// The width of the next book's cover.
  static const double coverWidth = 120;

  /// The next book in the series.
  final BookItem next;

  /// The series' name, said above the cover; empty to leave it out.
  final String series;

  /// Called with [next] when the button is tapped.
  final ValueChanged<BookItem> onOpen;

  /// Builds [next]'s cover image; asked only when [BookItem.hasCover]. Null
  /// draws the placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// Whether to draw the "The end" heading and outer vertical padding; set
  /// false when placed inside `QuarkBookEndPanel`, which supplies both.
  final bool showHeading;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final next = this.next;
    final coverBuilder = this.coverBuilder;
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: tokens.spacingMd,
      children: [
        if (showHeading)
          Text(
            'The end',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: tokens.foreground,
              fontSize: 20,
              fontWeight: FontWeight.w600,
            ),
          ),
        Text(
          series.isEmpty
              ? 'The next book in the series is ready.'
              : 'The next book in $series is ready.',
          textAlign: TextAlign.center,
          style: TextStyle(color: tokens.mutedForeground),
        ),
        ExcludeSemantics(
          child: SizedBox(
            width: coverWidth,
            child: QuarkBookCover(
              title: next.title,
              author: next.author,
              progress: next.progress,
              finished: next.finished,
              isPdf: next.isPdf,
              coverBuilder: next.hasCover && coverBuilder != null
                  ? (context) => coverBuilder(context, next)
                  : null,
            ),
          ),
        ),
        FilledButton(
          key: ValueKey('book_next_${next.id}'),
          onPressed: () => onOpen(next),
          child: Text(
            'Next: ${next.title}',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
    if (!showHeading) return column;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingMd,
            vertical: tokens.spacingXl,
          ),
          child: column,
        ),
      ),
    );
  }
}
