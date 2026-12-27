import 'package:material_ui/material_ui.dart';

import '../models/book_item.dart';
import '../models/book_offline_state.dart';
import '../theme/quark_tokens.dart';
import 'book_menu_button.dart';
import 'book_offline_badge.dart';
import 'book_select_check.dart';
import 'quark_book_cover.dart';

/// One book in a `QuarkBookGrid` or a `QuarkBookShelfRow`: its cover, and its
/// title and author under it. The tile is one tap target, read by screen
/// readers as the title, the author and how far along the book is.
///
/// When any of the menu's callbacks is set, a three-dot [BookMenuButton]
/// sits beside the author and a long press on the tile opens the same menu.
///
/// While books are being selected, [selected] is true or false rather than
/// null: the cover wears a [BookSelectCheck] in its corner, the menu steps
/// aside, and a tap still calls [onOpen], which the caller reads as toggling
/// the book.
///
/// Key prefixes: `<keyPrefix>_tile_<id>` on the tappable tile,
/// `<keyPrefix>_menu_<id>` on the menu button and `book_check_<id>` on the
/// check, with [keyPrefix] `book` by default.
class BookGridTile extends StatelessWidget {
  /// Shows [book], calling [onOpen] with it when tapped.
  const BookGridTile({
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
    this.selected,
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

  /// Called with the book whose menu\'s **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Called with [book] when **Add to collection…** is chosen from its menu.
  final ValueChanged<BookItem>? onAddToCollection;

  /// Called with [book] when **Remove from collection** is chosen from its
  /// menu.
  final ValueChanged<BookItem>? onRemoveFromCollection;

  /// Called with [book] when **Select** is chosen from its menu.
  final ValueChanged<BookItem>? onSelect;

  /// Called with [book] when **Save on this phone** is chosen from its menu.
  final ValueChanged<BookItem>? onSaveOffline;

  /// Called with [book] when **Cancel download** is chosen from its menu.
  final ValueChanged<BookItem>? onCancelOffline;

  /// Called with [book] when **Remove from this phone** is chosen from its menu.
  final ValueChanged<BookItem>? onRemoveOffline;

  /// Menu label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Menu label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Plain badge label shown when [book] is saved on this device.
  final String savedOfflineLabel;

  /// Whether [book] is selected while books are being selected; null when
  /// they are not, which draws no check.
  final bool? selected;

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
    void openMenu() => showBookMenu(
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
            if (book.isAudiobook) 'Audiobook',
            if (book.offlineState?.isSaved == true) savedOfflineLabel,
            if (book.progressLabel.isNotEmpty) book.progressLabel,
          ].join(', '),
          // The words below are folded into the label, so the tap is given
          // here rather than left on the excluded InkWell.
          excludeSemantics: true,
          selected: selected,
          onTap: () => onOpen(book),
          onLongPress: hasMenu ? openMenu : null,
          child: Material(
            type: MaterialType.transparency,
            borderRadius: radius,
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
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
                      isAudiobook: book.isAudiobook,
                      offlineState: book.offlineState,
                      savedOfflineLabel: savedOfflineLabel,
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
                          if (book.offlineState != null &&
                              book.offlineState!.status !=
                                  BookOfflineStatus.notSaved) ...[
                            SizedBox(height: tokens.spacingXs),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: BookOfflineBadge(
                                state: book.offlineState!,
                                savedLabel: savedOfflineLabel,
                                keyPrefix: '${keyPrefix}_offline_${book.id}',
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (selected != null)
          Positioned(
            left: tokens.spacingSm,
            top: tokens.spacingSm,
            child: IgnorePointer(
              child: BookSelectCheck(
                key: ValueKey('book_check_${book.id}'),
                selected: selected,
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
              onAddToCollection: onAddToCollection,
              onRemoveFromCollection: onRemoveFromCollection,
              onSelect: onSelect,
              onSaveOffline: onSaveOffline,
              onCancelOffline: onCancelOffline,
              onRemoveOffline: onRemoveOffline,
              saveOfflineLabel: saveOfflineLabel,
              removeOfflineLabel: removeOfflineLabel,
              keyPrefix: keyPrefix,
            ),
          ),
      ],
    );
  }
}
