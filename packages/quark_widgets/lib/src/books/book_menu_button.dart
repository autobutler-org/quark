import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_menu_label.dart';
import '../models/book_item.dart';
import '../models/book_offline_state.dart';

/// A book's three-dot button: opens the menu [showBookMenu] builds under the
/// button: **About this book**, **Mark as finished**, **Mark as unread**, **Add to collection…**,
/// **Remove from collection** and **Select**, each when its callback is set.
///
/// Shared by the grid tile, `QuarkBookListRow` and `QuarkBookShelfRow`,
/// which also open the same menu on a long press.
///
/// Key prefix: `<keyPrefix>_menu_<id>` on the button, `book_menu_<id>` by
/// default; the menu's entries are `book_about_<id>`,
/// `book_save_offline_<id>`, `book_cancel_offline_<id>`,
/// `book_remove_offline_<id>`, `book_mark_finished_<id>`,
/// `book_mark_unread_<id>`, `book_add_to_collection_<id>`,
/// `book_remove_from_collection_<id>` and `book_select_<id>`.
class BookMenuButton extends StatelessWidget {
  /// The menu button for [book].
  const BookMenuButton({
    required this.book,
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
    this.keyPrefix = 'book',
    super.key,
  });

  /// The book the menu acts on.
  final BookItem book;

  /// Called with [book] when **Mark as finished** is chosen.
  final ValueChanged<BookItem>? onMarkFinished;

  /// Called with [book] when **Mark as unread** is chosen.
  final ValueChanged<BookItem>? onMarkUnread;

  /// Called with [book] when **About this book** is chosen.
  final ValueChanged<BookItem>? onAbout;

  /// Called with [book] when **Add to collection…** is chosen.
  final ValueChanged<BookItem>? onAddToCollection;

  /// Called with [book] when **Remove from collection** is chosen.
  final ValueChanged<BookItem>? onRemoveFromCollection;

  /// Called with [book] when **Select** is chosen.
  final ValueChanged<BookItem>? onSelect;

  /// Called with [book] when **Save on this phone** is chosen.
  final ValueChanged<BookItem>? onSaveOffline;

  /// Called with [book] when **Cancel download** is chosen while downloading.
  final ValueChanged<BookItem>? onCancelOffline;

  /// Called with [book] when **Remove from this phone** is chosen for a saved
  /// book.
  final ValueChanged<BookItem>? onRemoveOffline;

  /// Menu label for [onSaveOffline]; defaults to `'Save on this phone'`.
  final String saveOfflineLabel;

  /// Menu label for [onRemoveOffline]; defaults to `'Remove from this phone'`.
  final String removeOfflineLabel;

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
      onAddToCollection: onAddToCollection,
      onRemoveFromCollection: onRemoveFromCollection,
      onSelect: onSelect,
      onSaveOffline: onSaveOffline,
      onCancelOffline: onCancelOffline,
      onRemoveOffline: onRemoveOffline,
      saveOfflineLabel: saveOfflineLabel,
      removeOfflineLabel: removeOfflineLabel,
    ),
  );
}

/// Whether [showBookMenu] has anything to offer for [book]: About this book
/// for any book; offline save/cancel/remove actions when eligible; a finished
/// book can be marked unread, a started one either way, and an unread one
/// finished; and any book can be added to or removed from a collection, or
/// selected, when those callbacks are set.
bool bookMenuHasEntries(
  BookItem book, {
  ValueChanged<BookItem>? onMarkFinished,
  ValueChanged<BookItem>? onMarkUnread,
  ValueChanged<BookItem>? onAbout,
  ValueChanged<BookItem>? onAddToCollection,
  ValueChanged<BookItem>? onRemoveFromCollection,
  ValueChanged<BookItem>? onSelect,
  ValueChanged<BookItem>? onSaveOffline,
  ValueChanged<BookItem>? onCancelOffline,
  ValueChanged<BookItem>? onRemoveOffline,
}) =>
    onAbout != null ||
    _canOfferOffline(
      book,
      onSaveOffline: onSaveOffline,
      onCancelOffline: onCancelOffline,
      onRemoveOffline: onRemoveOffline,
    ) ||
    (!book.finished && onMarkFinished != null) ||
    (_canMarkUnread(book) && onMarkUnread != null) ||
    onAddToCollection != null ||
    onRemoveFromCollection != null ||
    onSelect != null;

bool _canMarkUnread(BookItem book) => book.finished || book.progress > 0;

bool _canOfferOffline(
  BookItem book, {
  ValueChanged<BookItem>? onSaveOffline,
  ValueChanged<BookItem>? onCancelOffline,
  ValueChanged<BookItem>? onRemoveOffline,
}) {
  if (book.isAudiobook) return false;
  final status = book.offlineState?.status ?? BookOfflineStatus.notSaved;
  return switch (status) {
    BookOfflineStatus.downloading => onCancelOffline != null,
    BookOfflineStatus.saved => onRemoveOffline != null,
    BookOfflineStatus.notSaved ||
    BookOfflineStatus.failed => onSaveOffline != null,
  };
}

/// Opens [book]'s menu over [anchor], the widget whose context is given:
/// **About this book**, offline save/cancel/remove when set, **Mark as
/// finished** unless the book is finished, **Mark as unread** when it is
/// finished or started, then **Add to collection…**, **Remove from
/// collection** and **Select**. Each entry shows only when its callback is
/// set, and the chosen one is called with [book].
Future<void> showBookMenu(
  BuildContext anchor,
  BookItem book, {
  ValueChanged<BookItem>? onMarkFinished,
  ValueChanged<BookItem>? onMarkUnread,
  ValueChanged<BookItem>? onAbout,
  ValueChanged<BookItem>? onAddToCollection,
  ValueChanged<BookItem>? onRemoveFromCollection,
  ValueChanged<BookItem>? onSelect,
  ValueChanged<BookItem>? onSaveOffline,
  ValueChanged<BookItem>? onCancelOffline,
  ValueChanged<BookItem>? onRemoveOffline,
  String saveOfflineLabel = 'Save on this phone',
  String removeOfflineLabel = 'Remove from this phone',
}) async {
  PopupMenuItem<ValueChanged<BookItem>> entry(
    String key,
    ValueChanged<BookItem> action,
    IconData icon,
    String label,
  ) => PopupMenuItem(
    key: ValueKey('${key}_${book.id}'),
    value: action,
    // The words wrap rather than run past a narrow menu at a large text size.
    child: quarkMenuLabel(
      leading: Icon(icon),
      label: Flexible(child: Text(label)),
    ),
  );
  final offlineStatus = book.offlineState?.status ?? BookOfflineStatus.notSaved;
  final items = <PopupMenuEntry<ValueChanged<BookItem>>>[
    if (onAbout != null)
      entry('book_about', onAbout, QuarkIcons.info_outline, 'About this book'),
    if (!book.isAudiobook &&
        (offlineStatus == BookOfflineStatus.notSaved ||
            offlineStatus == BookOfflineStatus.failed) &&
        onSaveOffline != null)
      entry(
        'book_save_offline',
        onSaveOffline,
        QuarkIcons.download_outlined,
        saveOfflineLabel,
      ),
    if (!book.isAudiobook &&
        offlineStatus == BookOfflineStatus.downloading &&
        onCancelOffline != null)
      entry(
        'book_cancel_offline',
        onCancelOffline,
        QuarkIcons.close,
        'Cancel download',
      ),
    if (!book.isAudiobook &&
        offlineStatus == BookOfflineStatus.saved &&
        onRemoveOffline != null)
      entry(
        'book_remove_offline',
        onRemoveOffline,
        QuarkIcons.delete_outline,
        removeOfflineLabel,
      ),
    if (!book.finished && onMarkFinished != null)
      entry(
        'book_mark_finished',
        onMarkFinished,
        QuarkIcons.check,
        'Mark as finished',
      ),
    if (_canMarkUnread(book) && onMarkUnread != null)
      entry(
        'book_mark_unread',
        onMarkUnread,
        QuarkIcons.restart,
        'Mark as unread',
      ),
    if (onAddToCollection != null)
      entry(
        'book_add_to_collection',
        onAddToCollection,
        QuarkIcons.playlist_add,
        'Add to collection…',
      ),
    if (onRemoveFromCollection != null)
      entry(
        'book_remove_from_collection',
        onRemoveFromCollection,
        QuarkIcons.remove_circle_outline,
        'Remove from collection',
      ),
    if (onSelect != null)
      entry('book_select', onSelect, QuarkIcons.check_circle_outline, 'Select'),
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
