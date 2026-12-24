import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The body of About this book (#4896): [QuarkBookDetails] for
/// [BooksController.aboutItem], rebuilt as the controller changes, so its
/// details fill in as they come and a book marked from here shows the change.
///
/// The page opens it with `showQuarkSheet`, a side panel on a wide screen,
/// and says what each action does. It draws nothing once the controller has
/// closed About.
///
/// Authors and the series are plain text until they have pages of their own
/// (#4893). **Add to collection…** opens the collections sheet (#4895).
class BookDetailsSheet extends StatelessWidget {
  /// About the book [controller] is showing.
  const BookDetailsSheet({
    required this.controller,
    required this.onRead,
    required this.onMarkFinished,
    required this.onMarkUnread,
    required this.onDownload,
    required this.onShowInFiles,
    required this.onAddToCollection,
    required this.onEdit,
    this.onSaveOffline,
    this.onCancelOffline,
    this.onRemoveOffline,
    this.saveOfflineLabel = 'Save on this phone',
    this.removeOfflineLabel = 'Remove from this phone',
    this.savedOfflineLabel = 'Saved on this phone',
    super.key,
  });

  /// Holds the book and its details.
  final BooksController controller;

  /// Called by Read or Continue with the book.
  final ValueChanged<BookItem> onRead;

  /// Called by Mark as finished with the book.
  final ValueChanged<BookItem> onMarkFinished;

  /// Called by Mark as unread with the book.
  final ValueChanged<BookItem> onMarkUnread;

  /// Called by Download with the book.
  final ValueChanged<BookItem> onDownload;

  /// Called by Show in Files with the book.
  final ValueChanged<BookItem> onShowInFiles;

  /// Called by Add to collection… with the book.
  final ValueChanged<BookItem> onAddToCollection;

  /// Called by Edit details with the book, offered to someone who can change
  /// it (#5228).
  final ValueChanged<Book> onEdit;

  /// Called by Save on this phone with the book (#4920).
  final ValueChanged<BookItem>? onSaveOffline;

  /// Called by Cancel download with the book (#4920).
  final ValueChanged<BookItem>? onCancelOffline;

  /// Called by Remove from this phone with the book (#4920).
  final ValueChanged<BookItem>? onRemoveOffline;

  /// Button label for [onSaveOffline].
  final String saveOfflineLabel;

  /// Button label for [onRemoveOffline].
  final String removeOfflineLabel;

  /// Badge label when saved locally.
  final String savedOfflineLabel;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final details = controller.aboutItem;
      final item = controller.aboutBook;
      final book = controller.about;
      if (details == null || item == null || book == null) {
        return const SizedBox.shrink();
      }
      final error = controller.aboutError;
      return QuarkBookDetails(
        book: details,
        coverBuilder: book.hasCover
            ? (_) => BookCoverImage(
                path: book.path,
                serial: book.deviceSerial,
                version: book.coverVersion,
              )
            : null,
        loading: controller.aboutLoading,
        error: error == null
            ? null
            : Errors.message(error, "load this book's details"),
        descriptionExpanded: controller.descriptionExpanded,
        onToggleDescription: controller.toggleDescription,
        onRead: () => onRead(item),
        onMarkFinished: () => onMarkFinished(item),
        onMarkUnread: () => onMarkUnread(item),
        onDownload: book.isFolder ? null : () => onDownload(item),
        onSaveOffline: onSaveOffline == null
            ? null
            : () => onSaveOffline!(item),
        onCancelOffline: onCancelOffline == null
            ? null
            : () => onCancelOffline!(item),
        onRemoveOffline: onRemoveOffline == null
            ? null
            : () => onRemoveOffline!(item),
        saveOfflineLabel: saveOfflineLabel,
        removeOfflineLabel: removeOfflineLabel,
        savedOfflineLabel: savedOfflineLabel,
        onShowInFiles: () => onShowInFiles(item),
        onAddToCollection: () => onAddToCollection(item),
        onEdit: controller.canEditAbout ? () => onEdit(book) : null,
      );
    },
  );
}
