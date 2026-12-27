import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../models/book_offline_state.dart';
import '../theme/quark_tokens.dart';
import 'book_menu_button.dart';
import 'book_offline_badge.dart';
import 'book_select_check.dart';
import 'quark_book_cover.dart';

/// One book as a list row: a small cover, the title, the author (and the
/// drive, when [BookItem.drive] is set), and how far along the book is.
///
/// The row is one tap target at least [minHeight] tall. The cover is a
/// compact `QuarkBookCover`, so the words beside it say "PDF" and
/// "Finished" rather than a badge and a check too small to read. The cover
/// image comes from [coverBuilder], asked only when [BookItem.hasCover].
/// A list about something other than progress passes [detail], which takes
/// the progress line's place: the Books page's Notes tab says how many
/// highlights, notes and bookmarks the book holds.
///
/// When any of the menu's callbacks is set, a three-dot menu ends the row,
/// also opened by a long press, offering **About this book**, **Mark as finished**, **Mark as
/// unread**, **Add to collection…**, **Remove from collection** and
/// **Select**, each when its callback is set.
///
/// While books are being selected, [selected] is true or false rather than
/// null: a check starts the row, the menu steps aside, and a tap still calls
/// [onOpen], for the caller to toggle the book.
///
/// Key prefixes: `book_tile_<id>` on the tappable row, `book_menu_<id>` on its
/// menu button, `book_check_<id>` on its check while selecting, and
/// `book_about_<id>`, `book_mark_finished_<id>`, `book_mark_unread_<id>`,
/// `book_add_to_collection_<id>`, `book_remove_from_collection_<id>` and
/// `book_select_<id>` on the menu's entries.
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
    this.onAddToCollection,
    this.onRemoveFromCollection,
    this.onSelect,
    this.onSaveOffline,
    this.onCancelOffline,
    this.onRemoveOffline,
    this.saveOfflineLabel = 'Save on this phone',
    this.removeOfflineLabel = 'Remove from this phone',
    this.savedOfflineLabel = 'Saved on this phone',
    this.detail,
    this.selected,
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

  /// Called with the book whose menu\'s **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Called with [book] when its menu's **Add to collection…** is chosen.
  final ValueChanged<BookItem>? onAddToCollection;

  /// Called with [book] when its menu's **Remove from collection** is chosen.
  final ValueChanged<BookItem>? onRemoveFromCollection;

  /// Called with [book] when its menu's **Select** is chosen.
  final ValueChanged<BookItem>? onSelect;

  /// Called with [book] when its menu's **Save on this phone** is chosen.
  final ValueChanged<BookItem>? onSaveOffline;

  /// Called with [book] when its menu's **Cancel download** is chosen.
  final ValueChanged<BookItem>? onCancelOffline;

  /// Called with [book] when its menu's **Remove from this phone** is chosen.
  final ValueChanged<BookItem>? onRemoveOffline;

  /// Menu label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Menu label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Plain badge label shown on saved books.
  final String savedOfflineLabel;

  /// Words for the row's last line, in place of how far along the book is.
  /// Null shows the progress.
  final String? detail;

  /// Whether [book] is selected while books are being selected; null when
  /// they are not, which draws no check.
  final bool? selected;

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
      if (book.isAudiobook) 'Audiobook',
      detail ?? book.progressLabel,
    ].where((part) => part.isNotEmpty).join(' · ');
    final selected = this.selected;
    final hasMenu =
        selected == null &&
        bookMenuHasEntries(
          book,
          onMarkFinished: onMarkFinished,
          onMarkUnread: onMarkUnread,
          onAbout: onAbout,
          onAddToCollection: onAddToCollection,
          onRemoveFromCollection: onRemoveFromCollection,
          onSelect: onSelect,
          onSaveOffline: onSaveOffline,
          onCancelOffline: onCancelOffline,
          onRemoveOffline: onRemoveOffline,
        );
    return Material(
      type: MaterialType.transparency,
      child: Semantics(
        selected: selected,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('book_tile_${book.id}'),
          onTap: () => onOpen(book),
          onLongPress: hasMenu
              ? () => showBookMenu(
                  context,
                  book,
                  onMarkFinished: onMarkFinished,
                  onMarkUnread: onMarkUnread,
                  onAbout: onAbout,
                  onAddToCollection: onAddToCollection,
                  onRemoveFromCollection: onRemoveFromCollection,
                  onSelect: onSelect,
                  onSaveOffline: onSaveOffline,
                  onCancelOffline: onCancelOffline,
                  onRemoveOffline: onRemoveOffline,
                  saveOfflineLabel: saveOfflineLabel,
                  removeOfflineLabel: removeOfflineLabel,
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
                  if (selected != null)
                    BookSelectCheck(
                      key: ValueKey('book_check_${book.id}'),
                      selected: selected,
                    ),
                  SizedBox(
                    width: coverWidth,
                    child: QuarkBookCover(
                      title: book.title,
                      author: book.author,
                      progress: book.progress,
                      finished: book.finished,
                      isPdf: book.isPdf,
                      isAudiobook: book.isAudiobook,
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
                        if (book.offlineState != null &&
                            book.offlineState!.status !=
                                BookOfflineStatus.notSaved) ...[
                          SizedBox(height: tokens.spacingXs),
                          BookOfflineBadge(
                            state: book.offlineState!,
                            savedLabel: savedOfflineLabel,
                            showSize: true,
                            keyPrefix: 'book_row_offline_${book.id}',
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (hasMenu)
                    BookMenuButton(
                      book: book,
                      onMarkFinished: onMarkFinished,
                      onMarkUnread: onMarkUnread,
                      onAbout: onAbout,
                      onAddToCollection: onAddToCollection,
                      onRemoveFromCollection: onRemoveFromCollection,
                      onSelect: onSelect,
                      onSaveOffline: onSaveOffline,
                      onCancelOffline: onCancelOffline,
                      onRemoveOffline: onRemoveOffline,
                      saveOfflineLabel: saveOfflineLabel,
                      removeOfflineLabel: removeOfflineLabel,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
