import 'package:material_ui/material_ui.dart';

import '../../models/book_details_item.dart';
import '../../theme/quark_tokens.dart';
import '../quark_book_cover.dart';

/// The top of `QuarkBookDetails`: the cover beside the title, the authors
/// and the series. An author or the series is a link when its callback is
/// set, and plain text when it is not.
///
/// Key prefixes: `book_details_author_<index>` and `book_details_series`.
class BookDetailsHeader extends StatelessWidget {
  /// The header for [book].
  const BookDetailsHeader({
    required this.book,
    this.coverBuilder,
    this.onAuthor,
    this.onSeries,
    super.key,
  });

  /// How wide the cover is drawn.
  static const double coverWidth = 96;

  /// The book.
  final BookDetailsItem book;

  /// Builds the cover image; null draws the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Called with the author tapped; null leaves the authors as text.
  final ValueChanged<String>? onAuthor;

  /// Called when the series is tapped; null leaves it as text.
  final VoidCallback? onSeries;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final onAuthor = this.onAuthor;
    final onSeries = this.onSeries;
    final link = TextStyle(
      color: tokens.primary,
      decoration: TextDecoration.underline,
      decorationColor: tokens.primary,
    );
    final muted = TextStyle(color: tokens.secondaryForeground);
    final series = book.seriesLabel;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: tokens.spacingMd,
      children: [
        SizedBox(
          width: coverWidth,
          child: QuarkBookCover(
            title: book.title,
            author: book.authors.join(', '),
            progress: book.progress,
            finished: book.finished,
            isPdf: book.isPdf,
            isAudiobook: book.isAudiobook,
            coverBuilder: coverBuilder,
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingXs,
            children: [
              Text(
                book.title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (book.authors.isNotEmpty)
                Wrap(
                  children: [
                    for (final (i, author) in book.authors.indexed)
                      onAuthor == null
                          ? Text(
                              i < book.authors.length - 1
                                  ? '$author, '
                                  : author,
                              key: ValueKey('book_details_author_$i'),
                              style: muted,
                            )
                          : Padding(
                              padding: const EdgeInsetsDirectional.only(end: 8),
                              child: InkWell(
                                mouseCursor: WidgetStateMouseCursor.clickable,
                                key: ValueKey('book_details_author_$i'),
                                onTap: () => onAuthor(author),
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight: kMinInteractiveDimension,
                                  ),
                                  child: Align(
                                    widthFactor: 1,
                                    child: Text(author, style: link),
                                  ),
                                ),
                              ),
                            ),
                  ],
                ),
              if (series.isNotEmpty)
                onSeries == null
                    ? Text(
                        series,
                        key: const ValueKey('book_details_series'),
                        style: muted,
                      )
                    : InkWell(
                        mouseCursor: WidgetStateMouseCursor.clickable,
                        key: const ValueKey('book_details_series'),
                        onTap: onSeries,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: kMinInteractiveDimension,
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            widthFactor: 1,
                            child: Text(series, style: link),
                          ),
                        ),
                      ),
            ],
          ),
        ),
      ],
    );
  }
}
