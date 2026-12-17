import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_menu_label.dart';
import '../models/book_item.dart';

/// A book's three-dot button: opens the menu [showBookMenu] builds, with
/// **About this book**, **Mark as finished** and **Mark as unread**, under
/// the button.
///
/// Shared by the grid tile, `QuarkBookListRow` and `QuarkBookShelfRow`,
/// which also open the same menu on a long press.
///
/// Key prefix: `<keyPrefix>_menu_<id>` on the button, `book_menu_<id>` by
/// default; the menu's entries are `book_about_<id>`,
/// `book_mark_finished_<id>` and `book_mark_unread_<id>`.
class BookMenuButton extends StatelessWidget {
  /// The menu button for [book].
  const BookMenuButton({
    required this.book,
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAbout,
    this.keyPrefix = 'book',
    super.key,
  });

  /// The book the menu acts on.
  final BookItem book;

  /// Called with [book] when **Mark as finished** is chosen.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with [book] when **Mark as unread** is chosen.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with the book whose menu's **About this book** was chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Starts the button's key, so two lists showing one book key it apart.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) => IconButton(
    key: ValueKey('${keyPrefix}_menu_${book.id}'),
    tooltip: 'More options',
    icon: const Icon(QuarkIcons.more_vert),
    onPressed: () => showBookMenu(
      context,
      book,
      onMarkFinished: onMarkFinished,
      onMarkUnread: onMarkUnread,
      onAbout: onAbout,
    ),
  );
}

/// Whether [showBookMenu] has anything to offer for [book]: About this book
/// for any book, and a finished book can be marked unread, a started one
/// either way, and an unread one finished.
bool bookMenuHasEntries(
  BookItem book, {
  ValueChanged<BookItem>? onMarkFinished,
  ValueChanged<BookItem>? onMarkUnread,
  ValueChanged<BookItem>? onAbout,
}) =>
    onAbout != null ||
    (!book.finished && onMarkFinished != null) ||
    (_canMarkUnread(book) && onMarkUnread != null);

bool _canMarkUnread(BookItem book) => book.finished || book.progress > 0;

/// Opens [book]'s menu over [anchor], the widget whose context is given:
/// **About this book**, **Mark as finished** unless the book is finished, and **Mark as unread**
/// when it is finished or started. Each entry shows only when its callback is
/// set, and the chosen one is called with [book].
Future<void> showBookMenu(
  BuildContext anchor,
  BookItem book, {
  ValueChanged<BookItem>? onMarkFinished,
  ValueChanged<BookItem>? onMarkUnread,
  ValueChanged<BookItem>? onAbout,
}) async {
  final items = <PopupMenuEntry<ValueChanged<BookItem>>>[
    if (onAbout != null)
      PopupMenuItem(
        key: ValueKey('book_about_${book.id}'),
        value: onAbout,
        child: quarkMenuLabel(
          leading: const Icon(QuarkIcons.info_outline),
          label: const Text('About this book'),
        ),
      ),
    if (!book.finished && onMarkFinished != null)
      PopupMenuItem(
        key: ValueKey('book_mark_finished_${book.id}'),
        value: onMarkFinished,
        child: quarkMenuLabel(
          leading: const Icon(QuarkIcons.check_circle_outline),
          label: const Text('Mark as finished'),
        ),
      ),
    if (_canMarkUnread(book) && onMarkUnread != null)
      PopupMenuItem(
        key: ValueKey('book_mark_unread_${book.id}'),
        value: onMarkUnread,
        child: quarkMenuLabel(
          leading: const Icon(QuarkIcons.restart),
          label: const Text('Mark as unread'),
        ),
      ),
  ];
  if (items.isEmpty) return;
  final box = anchor.findRenderObject()! as RenderBox;
  final overlay = Overlay.of(anchor).context.findRenderObject()! as RenderBox;
  final rect = Rect.fromPoints(
    box.localToGlobal(Offset.zero, ancestor: overlay),
    box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
  );
  final action = await showMenu<ValueChanged<BookItem>>(
    context: anchor,
    position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
    items: items,
  );
  action?.call(book);
}
