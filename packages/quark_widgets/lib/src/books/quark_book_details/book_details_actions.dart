import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/book_details_item.dart';
import '../../models/book_offline_state.dart';
import '../../theme/quark_tokens.dart';

/// The buttons of `QuarkBookDetails`, wrapping onto more lines on a narrow
/// screen: **Read** (or **Continue** for a started book), **Mark as
/// finished** for a book not finished, **Mark as unread** for one started or
/// finished, **Add to collection…**, **Download** and **Edit details**. A
/// button whose callback is null is left out.
///
/// Key prefixes: `book_details_read`, `book_details_mark_finished`,
/// `book_details_mark_unread`, `book_details_add_to_collection`,
/// `book_details_download` and `book_details_edit`.
class BookDetailsActions extends StatelessWidget {
  /// The actions for [book].
  const BookDetailsActions({
    required this.book,
    required this.onRead,
    this.onMarkFinished,
    this.onMarkUnread,
    this.onAddToCollection,
    this.onDownload,
    this.onSaveOffline,
    this.onCancelOffline,
    this.onRemoveOffline,
    this.saveOfflineLabel = 'Save on this phone',
    this.removeOfflineLabel = 'Remove from this phone',
    this.onEdit,
    super.key,
  });

  /// The book the actions are for.
  final BookDetailsItem book;

  /// Called by **Read** or **Continue**.
  final VoidCallback onRead;

  /// Called by **Mark as finished**.
  final VoidCallback? onMarkFinished;

  /// Called by **Mark as unread**.
  final VoidCallback? onMarkUnread;

  /// Called by **Add to collection…**.
  final VoidCallback? onAddToCollection;

  /// Called by **Download**.
  final VoidCallback? onDownload;

  /// Called by **Save on this phone**.
  final VoidCallback? onSaveOffline;

  /// Called by **Cancel download**.
  final VoidCallback? onCancelOffline;

  /// Called by **Remove from this phone**.
  final VoidCallback? onRemoveOffline;

  /// Button label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Button label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Called by **Edit details**.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final markFinished = onMarkFinished;
    final markUnread = onMarkUnread;
    final addToCollection = onAddToCollection;
    final download = onDownload;
    final saveOffline = onSaveOffline;
    final cancelOffline = onCancelOffline;
    final removeOffline = onRemoveOffline;
    final edit = onEdit;
    final canMarkUnread = book.finished || book.started;
    final offlineStatus =
        book.offlineState?.status ?? BookOfflineStatus.notSaved;
    return Wrap(
      spacing: tokens.spacingSm,
      runSpacing: tokens.spacingSm,
      children: [
        FilledButton.icon(
          key: const ValueKey('book_details_read'),
          onPressed: onRead,
          icon: Icon(
            book.isAudiobook
                ? QuarkIcons.headphones
                : QuarkIcons.menu_book_outlined,
          ),
          label: Text(
            book.started
                ? 'Continue'
                : book.isAudiobook
                ? 'Listen'
                : 'Read',
          ),
        ),
        if (!book.isAudiobook &&
            (offlineStatus == BookOfflineStatus.notSaved ||
                offlineStatus == BookOfflineStatus.failed) &&
            saveOffline != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_save_offline'),
            onPressed: saveOffline,
            icon: const Icon(QuarkIcons.download_outlined),
            label: Text(saveOfflineLabel),
          ),
        if (!book.isAudiobook &&
            offlineStatus == BookOfflineStatus.downloading &&
            cancelOffline != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_cancel_offline'),
            onPressed: cancelOffline,
            icon: const Icon(QuarkIcons.close),
            label: const Text('Cancel download'),
          ),
        if (!book.isAudiobook &&
            offlineStatus == BookOfflineStatus.saved &&
            removeOffline != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_remove_offline'),
            onPressed: removeOffline,
            icon: const Icon(QuarkIcons.delete_outline),
            label: Text(removeOfflineLabel),
          ),
        if (!book.finished && markFinished != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_mark_finished'),
            onPressed: markFinished,
            icon: const Icon(QuarkIcons.check_circle_outline),
            label: const Text('Mark as finished'),
          ),
        if (canMarkUnread && markUnread != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_mark_unread'),
            onPressed: markUnread,
            icon: const Icon(QuarkIcons.restart),
            label: const Text('Mark as unread'),
          ),
        if (addToCollection != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_add_to_collection'),
            onPressed: addToCollection,
            icon: const Icon(QuarkIcons.playlist_add),
            label: const Text('Add to collection…'),
          ),
        if (download != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_download'),
            onPressed: download,
            icon: const Icon(QuarkIcons.download_outlined),
            label: const Text('Download'),
          ),
        if (edit != null)
          OutlinedButton.icon(
            key: const ValueKey('book_details_edit'),
            onPressed: edit,
            icon: const Icon(QuarkIcons.edit_outlined),
            label: const Text('Edit details'),
          ),
      ],
    );
  }
}
