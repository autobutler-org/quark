import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_item.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'book_grid_tile.dart';

/// A "Continue reading" shelf: a heading and a row of books, in the order
/// given, that scrolls sideways. Each book shows a large cover, its title and
/// author, and how far along it is ("45% read"); a tap calls [onOpen].
///
/// At [arrowsBreakpoint] and wider, back and forward arrows beside the
/// heading scroll the row by most of its width, since a mouse cannot swipe;
/// each is disabled at its end. Under reduced motion they jump rather than
/// glide. On a phone the row is swiped.
///
/// When [onMarkFinished], [onMarkUnread], [onAbout] or [onAddToCollection] is set, each
/// book has a three-dot menu, also opened by a long press, offering **Mark as
/// finished**, **Mark as unread** and **Add to collection…**. Empty [books] draws nothing; a caller leaves the shelf
/// out instead.
///
/// The row lays every book out at once, so it suits a short list: the
/// Books page passes at most ten.
///
/// Key prefixes: `<keyPrefix>` on the shelf, `<keyPrefix>_back` and
/// `<keyPrefix>_forward` on the arrows, `<keyPrefix>_tile_<id>` on each book
/// and `<keyPrefix>_menu_<id>` on its menu button (with [keyPrefix]
/// `book_shelf` by default), and `book_about_<id>`, `book_mark_finished_<id>`,
/// `book_mark_unread_<id>` and `book_add_to_collection_<id>` on the menu's
/// entries. The shelf's keys differ
/// from the grid's, so a book on both is reached on either.
///
/// ```dart
/// QuarkBookShelfRow(
///   books: inProgress,
///   coverBuilder: (context, book) => Image.network(coverUrl(book)),
///   onOpen: resume,
///   onMarkFinished: markFinished,
///   onMarkUnread: markUnread,
/// );
/// ```
class QuarkBookShelfRow extends StatefulWidget {
  /// Shows [books] on a shelf headed [title].
  const QuarkBookShelfRow({
    required this.books,
    required this.onOpen,
    this.title = 'Continue reading',
    this.keyPrefix = 'book_shelf',
    this.coverBuilder,
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAbout,
    this.onAddToCollection,
    this.onSaveOffline,
    this.onCancelOffline,
    this.onRemoveOffline,
    this.saveOfflineLabel = 'Save on this phone',
    this.removeOfflineLabel = 'Remove from this phone',
    this.savedOfflineLabel = 'Saved on this phone',
    super.key,
  });

  /// The narrowest width that shows the arrows.
  static const double arrowsBreakpoint = 600;

  /// How wide each book on the shelf is, cover and words.
  static const double tileWidth = 156;

  /// The books, in order.
  final List<BookItem> books;

  /// Called with the book tapped.
  final ValueChanged<BookItem> onOpen;

  /// The heading over the row.
  final String title;

  /// Prefix for the shelf's keys, so two shelves on one page stay distinct.
  final String keyPrefix;

  /// Builds a book's cover image. Null draws every cover as a placeholder.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  /// Called with the book whose menu's **Mark as finished** was chosen. Null,
  /// with [onMarkUnread], leaves the books without a menu.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with the book whose menu's **Mark as unread** was chosen.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with the book whose menu\'s **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Called with the book whose menu's **Add to collection…** was chosen.
  final ValueChanged<BookItem>? onAddToCollection;

  /// Called with the book whose menu's **Save on this phone** was chosen.
  final ValueChanged<BookItem>? onSaveOffline;

  /// Called with the book whose menu's **Cancel download** was chosen.
  final ValueChanged<BookItem>? onCancelOffline;

  /// Called with the book whose menu's **Remove from this phone** was chosen.
  final ValueChanged<BookItem>? onRemoveOffline;

  /// Menu label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Menu label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Plain badge label shown on saved books.
  final String savedOfflineLabel;

  @override
  State<QuarkBookShelfRow> createState() => _QuarkBookShelfRowState();
}

class _QuarkBookShelfRowState extends State<QuarkBookShelfRow> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // The arrows follow the scroll position, to disable the one at its end.
    _scroll.addListener(_changed);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  bool get _canGoBack =>
      _scroll.hasClients &&
      _scroll.position.hasContentDimensions &&
      _scroll.offset > _scroll.position.minScrollExtent;

  bool get _canGoForward =>
      _scroll.hasClients &&
      _scroll.position.hasContentDimensions &&
      _scroll.offset < _scroll.position.maxScrollExtent;

  void _page(int direction) {
    final position = _scroll.position;
    final target =
        (_scroll.offset +
                direction * math.max(position.viewportDimension * 0.8, 1))
            .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (reduceMotionOf(context)) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final books = widget.books;
    if (books.isEmpty) return const SizedBox.shrink();
    final tokens = QuarkTokens.of(context);
    final prefix = widget.keyPrefix;
    return LayoutBuilder(
      key: ValueKey(prefix),
      builder: (context, constraints) {
        final arrows =
            constraints.maxWidth >= QuarkBookShelfRow.arrowsBreakpoint;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        widget.title,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: tokens.foreground,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ),
                  if (arrows) ...[
                    IconButton(
                      key: ValueKey('${prefix}_back'),
                      tooltip: 'Previous books',
                      icon: const Icon(QuarkIcons.chevron_left),
                      onPressed: _canGoBack ? () => _page(-1) : null,
                    ),
                    IconButton(
                      key: ValueKey('${prefix}_forward'),
                      tooltip: 'More books',
                      icon: const Icon(QuarkIcons.chevron_right),
                      onPressed: _canGoForward ? () => _page(1) : null,
                    ),
                  ],
                ],
              ),
            ),
            // Content dimensions arrive after the first layout; this tells
            // the arrows they can be enabled.
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (_) {
                _changed();
                return false;
              },
              child: SingleChildScrollView(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: tokens.spacingSm,
                  children: [
                    for (final book in books)
                      SizedBox(
                        width: QuarkBookShelfRow.tileWidth,
                        child: BookGridTile(
                          book: book,
                          onOpen: widget.onOpen,
                          coverBuilder: widget.coverBuilder,
                          onMarkFinished: widget.onMarkFinished,
                          onMarkUnread: widget.onMarkUnread,
                          onAbout: widget.onAbout,
                          onAddToCollection: widget.onAddToCollection,
                          onSaveOffline: widget.onSaveOffline,
                          onCancelOffline: widget.onCancelOffline,
                          onRemoveOffline: widget.onRemoveOffline,
                          saveOfflineLabel: widget.saveOfflineLabel,
                          removeOfflineLabel: widget.removeOfflineLabel,
                          savedOfflineLabel: widget.savedOfflineLabel,
                          showProgressLabel: true,
                          keyPrefix: prefix,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
