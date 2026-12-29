import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The book reader's "More" menu in its top bar (#4842, #4920): Save on this
/// phone / Cancel download / Remove from this phone off the web, Download,
/// Open with… where this device can hand a file to another app, and for a PDF
/// on the web, Open in the browser's viewer (#4902).
///
/// Keys: `book_reader_menu` on the button, `book_reader_save_offline`,
/// `book_reader_cancel_offline`, `book_reader_remove_offline`,
/// `book_reader_download`, `book_reader_open_with` and
/// `book_reader_open_in_browser` on the entries.
class BookReaderMenu extends StatelessWidget {
  /// Saves a copy of the book file to the user's device.
  final VoidCallback onDownload;

  /// Opens the share sheet for the book. Null hides the item.
  final VoidCallback? onShare;

  /// Opens the book in another app; null leaves the entry out, as on the web.
  final VoidCallback? onOpenWith;

  /// Opens the file in the browser's own viewer, for printing or filling in
  /// a form; null leaves the entry out.
  final VoidCallback? onOpenInBrowser;

  /// Current offline availability state of this book; null hides offline
  /// entries (as on web).
  final BookOfflineItemState? offlineState;

  /// Starts saving the book into private app storage for offline reading.
  final VoidCallback? onSaveOffline;

  /// Cancels an active offline download.
  final VoidCallback? onCancelOffline;

  /// Removes the saved book from private app storage.
  final VoidCallback? onRemoveOffline;

  /// Label for [onSaveOffline]; defaults to `'Save on this phone'`.
  final String saveOfflineLabel;

  /// Label for [onRemoveOffline]; defaults to `'Remove from this phone'`.
  final String removeOfflineLabel;

  const BookReaderMenu({
    required this.onDownload,
    this.onShare,
    this.onOpenWith,
    this.onOpenInBrowser,
    this.offlineState,
    this.onSaveOffline,
    this.onCancelOffline,
    this.onRemoveOffline,
    this.saveOfflineLabel = 'Save on this phone',
    this.removeOfflineLabel = 'Remove from this phone',
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final onOpenWith = this.onOpenWith;
    final onOpenInBrowser = this.onOpenInBrowser;
    final onShare = this.onShare;
    final status = offlineState?.status;
    return QuarkBarMenuButton(
      buttonKey: const ValueKey('book_reader_menu'),
      icon: QuarkIcons.more_vert,
      tooltip: 'More',
      menuChildren: [
        if ((status == BookOfflineStatus.notSaved ||
                status == BookOfflineStatus.failed) &&
            onSaveOffline != null)
          MenuItemButton(
            key: const ValueKey('book_reader_save_offline'),
            leadingIcon: const Icon(QuarkIcons.download_outlined),
            onPressed: onSaveOffline,
            child: Text(saveOfflineLabel),
          ),
        if (status == BookOfflineStatus.downloading && onCancelOffline != null)
          MenuItemButton(
            key: const ValueKey('book_reader_cancel_offline'),
            leadingIcon: const Icon(QuarkIcons.close),
            onPressed: onCancelOffline,
            child: const Text('Cancel download'),
          ),
        if (status == BookOfflineStatus.saved && onRemoveOffline != null)
          MenuItemButton(
            key: const ValueKey('book_reader_remove_offline'),
            leadingIcon: const Icon(QuarkIcons.delete_outline),
            onPressed: onRemoveOffline,
            child: Text(removeOfflineLabel),
          ),
        MenuItemButton(
          key: const ValueKey('book_reader_download'),
          leadingIcon: const Icon(QuarkIcons.download_outlined),
          onPressed: onDownload,
          child: const Text('Download'),
        ),
        if (onShare != null)
          MenuItemButton(
            key: const ValueKey('book_reader_share'),
            leadingIcon: const Icon(QuarkIcons.share_outlined),
            onPressed: onShare,
            child: const Text('Share…'),
          ),
        if (onOpenWith != null)
          MenuItemButton(
            key: const ValueKey('book_reader_open_with'),
            leadingIcon: const Icon(QuarkIcons.open_in_new),
            onPressed: onOpenWith,
            child: const Text('Open with…'),
          ),
        if (onOpenInBrowser != null)
          MenuItemButton(
            key: const ValueKey('book_reader_open_in_browser'),
            leadingIcon: const Icon(QuarkIcons.open_in_browser),
            onPressed: onOpenInBrowser,
            child: const Text("Open in the browser's viewer"),
          ),
      ],
    );
  }
}
