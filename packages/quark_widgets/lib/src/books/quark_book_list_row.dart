import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../theme/quark_tokens.dart';
import 'book_menu_button.dart';
import 'quark_book_cover.dart';

/// One book as a list row: a small cover, the title, the author (and the
/// drive, when [BookItem.drive] is set), and how far along the book is.
///
/// The row is one tap target at least [minHeight] tall. The cover is a
/// compact `QuarkBookCover`, so the words beside it say "PDF" and
/// "Finished" rather than a badge and a check too small to read. The cover
/// image comes from [coverBuilder], asked only when [BookItem.hasCover].
///
/// When [onMarkFinished], [onMarkUnread] or [onAbout] is set, a three-dot
/// menu ends the row, also opened by a long press, offering **About this
/// book**, **Mark as finished** and **Mark as unread**.
///
/// Key prefixes: `book_tile_<id>` on the tappable row, `book_menu_<id>` on its
/// menu button, and `book_mark_finished_<id>` and `book_mark_unread_<id>` on
/// the menu's entries.
///
/// ```dart
/// QuarkBookListRow(
///   book: book,
///   coverBuilder: (context, book) => Image.network(coverUrl(book)),
///   onOpen: open,
/// );
/// ```
class QuarkBookListRow extends StatelessWidget {
  /// Shows [book] as a row.
  const QuarkBookListRow({
    required this.book,
    required this.onOpen,
    this.coverBuilder,
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAbout,
    super.key,
  });

  /// The shortest the row gets, a comfortable target for any finger.
  static const double minHeight = 72;

  /// The width of the cover at the row's start.
  static const double coverWidth = 44;

  /// The book to show.
  final BookItem book;

  /// Called with [book] when the row is tapped.
  final ValueChanged<BookItem> onOpen;

  /// Builds the book's cover image. Null draws the placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// Called with [book] when its menu's **Mark as finished** is chosen. Null,
  /// with [onMarkUnread], leaves the row without a menu.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with [book] when its menu's **Mark as unread** is chosen.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with the book whose menu's **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final book = this.book;
    final coverBuilder = this.coverBuilder;
    final byline = [
      book.author,
      book.drive,
    ].where((part) => part.isNotEmpty).join(' · ');
    final status = [
      if (book.isPdf) 'PDF',
      book.progressLabel,
    ].where((part) => part.isNotEmpty).join(' · ');
    final hasMenu = bookMenuHasEntries(
      book,
      onMarkFinished: onMarkFinished,
      onMarkUnread: onMarkUnread,
      onAbout: onAbout,
    );
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('book_tile_${book.id}'),
        onTap: () => onOpen(book),
        onLongPress: hasMenu
            ? () => showBookMenu(
                context,
                book,
                onMarkFinished: onMarkFinished,
                onMarkUnread: onMarkUnread,
                onAbout: onAbout,
              )
            : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingSm,
            ),
            child: Row(
              spacing: tokens.spacingMd,
              children: [
                SizedBox(
                  width: coverWidth,
                  child: QuarkBookCover(
                    title: book.title,
                    author: book.author,
                    progress: book.progress,
                    finished: book.finished,
                    isPdf: book.isPdf,
                    coverBuilder: book.hasCover && coverBuilder != null
                        ? (context) => coverBuilder(context, book)
                        : null,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: tokens.foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (byline.isNotEmpty)
                        Text(
                          byline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: tokens.mutedForeground),
                        ),
                      if (status.isNotEmpty)
                        Text(
                          status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.mutedForeground,
                            fontSize: 13,
                          ),
                        ),
                    ],
                  ),
                ),
                if (hasMenu)
                  BookMenuButton(
                    book: book,
                    onMarkFinished: onMarkFinished,
                    onMarkUnread: onMarkUnread,
                    onAbout: onAbout,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
