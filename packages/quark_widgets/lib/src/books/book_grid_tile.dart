import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../theme/quark_tokens.dart';
import 'book_menu_button.dart';
import 'quark_book_cover.dart';

/// One book in a `QuarkBookGrid` or a `QuarkBookShelfRow`: its cover, and its
/// title and author under it. The tile is one tap target, read by screen
/// readers as the title, the author and how far along the book is.
///
/// When [onMarkFinished], [onMarkUnread] or [onAbout] is set, a three-dot
/// [BookMenuButton] sits beside the author and a long press on the tile opens
/// the same menu.
///
/// Key prefixes: `<keyPrefix>_tile_<id>` on the tappable tile and
/// `<keyPrefix>_menu_<id>` on the menu button, with [keyPrefix] `book` by
/// default.
class BookGridTile extends StatelessWidget {
  /// Shows [book], calling [onOpen] with it when tapped.
  const BookGridTile({
    required this.book,
    required this.onOpen,
    this.coverBuilder,
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAbout,
    this.showProgressLabel = false,
    this.keyPrefix = 'book',
    super.key,
  });

  /// The book to show.
  final BookItem book;

  /// Called with [book] when the tile is tapped.
  final ValueChanged<BookItem> onOpen;

  /// Builds [book]'s cover image; asked only when [BookItem.hasCover].
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// Called with [book] when **Mark as finished** is chosen from its menu.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with [book] when **Mark as unread** is chosen from its menu.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with the book whose menu's **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Whether to write how far along the book is ("45% read") under the
  /// author, as the shelf does.
  final bool showProgressLabel;

  /// Starts the tile's keys, so two lists showing one book key it apart.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final book = this.book;
    final coverBuilder = this.coverBuilder;
    final radius = BorderRadius.circular(tokens.radiusMd);
    final hasMenu = bookMenuHasEntries(
      book,
      onMarkFinished: onMarkFinished,
      onMarkUnread: onMarkUnread,
      onAbout: onAbout,
    );
    void openMenu() => showBookMenu(
      context,
      book,
      onMarkFinished: onMarkFinished,
      onMarkUnread: onMarkUnread,
      onAbout: onAbout,
    );
    final muted = TextStyle(color: tokens.mutedForeground);
    return Stack(
      children: [
        Semantics(
          button: true,
          label: [
            book.title,
            if (book.author.isNotEmpty) 'by ${book.author}',
            if (book.isPdf) 'PDF',
            if (book.progressLabel.isNotEmpty) book.progressLabel,
          ].join(', '),
          // The words below are folded into the label, so the tap is given
          // here rather than left on the excluded InkWell.
          excludeSemantics: true,
          onTap: () => onOpen(book),
          onLongPress: hasMenu ? openMenu : null,
          child: Material(
            type: MaterialType.transparency,
            borderRadius: radius,
            child: InkWell(
              key: ValueKey('${keyPrefix}_tile_${book.id}'),
              borderRadius: radius,
              onTap: () => onOpen(book),
              onLongPress: hasMenu ? openMenu : null,
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingXs),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    QuarkBookCover(
                      title: book.title,
                      author: book.author,
                      progress: book.progress,
                      finished: book.finished,
                      isPdf: book.isPdf,
                      coverBuilder: book.hasCover && coverBuilder != null
                          ? (context) => coverBuilder(context, book)
                          : null,
                    ),
                    SizedBox(height: tokens.spacingSm),
                    // The words stop short of the menu button in the corner,
                    // and stand at least as tall as it, so it never covers
                    // the cover.
                    Container(
                      constraints: BoxConstraints(
                        minHeight: hasMenu ? kMinInteractiveDimension : 0,
                      ),
                      padding: EdgeInsets.only(
                        right: hasMenu ? kMinInteractiveDimension : 0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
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
                          if (book.author.isNotEmpty)
                            Text(
                              book.author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: muted,
                            ),
                          if (showProgressLabel &&
                              book.progressLabel.isNotEmpty)
                            Text(
                              book.progressLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: muted,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (hasMenu)
          Positioned(
            right: 0,
            bottom: 0,
            child: BookMenuButton(
              book: book,
              onMarkFinished: onMarkFinished,
              onMarkUnread: onMarkUnread,
              onAbout: onAbout,
              keyPrefix: keyPrefix,
            ),
          ),
      ],
    );
  }
}
