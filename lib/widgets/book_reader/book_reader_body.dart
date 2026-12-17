import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_reader_picture.dart';
import 'package:quark/widgets/book_reader/book_reader_refusal.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The book reader's surface (#4842): the disconnected state when the Quark
/// cannot be reached, [BookReaderRefusal] for a book whose pages cannot be
/// shown, and otherwise a [QuarkBookView] fed from [controller], opening at
/// the reader's saved place, inside a [QuarkBookTapRegion] that shows and
/// hides the bars.
///
/// The page is drawn in the reader's own text size (#4853), which already
/// starts from the device's text size, so the view does not scale it again.
///
/// After the last page of a book with a next one in its series, a
/// [QuarkBookNextUp] offers it (#4893); [onOpenNext] opens it.
///
/// Its colors come from the theme the page builds from the reader's palette
/// (#4859); with [dimPictures], pictures are drawn a little faded into a
/// dark page, never inverted.
class BookReaderBody extends StatelessWidget {
  /// The reader's state; the caller rebuilds this widget when it changes.
  final BookReaderController controller;

  /// Moves the view, for the actions later tickets add to the bar.
  final QuarkBookViewController? viewController;

  /// Called when the middle of the page is tapped.
  final VoidCallback onToggleBars;

  /// Saves the book to this device.
  final VoidCallback onDownload;

  /// Opens the book in another app; null where this device cannot.
  final VoidCallback? onOpenWith;

  /// Opens the next book in the series; null leaves it unoffered.
  final ValueChanged<Book>? onOpenNext;

  /// Whether pictures are dimmed so a white one does not glare on a dark
  /// page.
  final bool dimPictures;

  const BookReaderBody({
    required this.controller,
    required this.onToggleBars,
    required this.onDownload,
    this.onOpenWith,
    this.onOpenNext,
    this.viewController,
    this.dimPictures = false,
    super.key,
  });

  BookChapter _chapter(int index) {
    final blocks = controller.blocksOf(index);
    if (blocks != null) return BookChapterLoaded(blocks);
    final error = controller.chapterError(index);
    return error == null
        ? const BookChapterLoading()
        : BookChapterFailed(
            Errors.message(error, 'load this part of the book'),
          );
  }

  @override
  Widget build(BuildContext context) {
    final error = controller.error;
    final refusal = controller.refusal;
    final next = controller.next;
    final onOpenNext = this.onOpenNext;
    if (error != null && isQuarkUnreachableError(error)) {
      return QuarkDisconnectedView(
        hostAddress: AppSettings.instance.activeHost,
        onRetry: controller.load,
      );
    }
    if (refusal != null) {
      return BookReaderRefusal(
        code: refusal,
        onDownload: onDownload,
        onOpenWith: onOpenWith,
      );
    }
    return QuarkBookTapRegion(
      // Only a book on screen hides the bar; back stays while it opens.
      onCenterTap: controller.isLoading || error != null ? null : onToggleBars,
      child: MediaQuery.withNoTextScaling(
        child: QuarkBookView(
          // The view reads where it opens only when it is made, so each book
          // the controller opens gets a view of its own.
          key: ObjectKey(controller.manifest),
          chapterCount: controller.chapterCount,
          chapterBuilder: _chapter,
          style: controller.readerStyle,
          isLoading: controller.isLoading,
          error: error == null ? null : Errors.message(error, 'open the book'),
          onRetry: controller.load,
          controller: viewController,
          initialLocator: controller.startLocator,
          onLocatorChanged: controller.savePosition,
          onChaptersNeeded: controller.keepChapters,
          onRetryChapter: controller.retryChapter,
          imageBuilder: (context, image) => Opacity(
            opacity: dimPictures ? ReaderConfig.dimmedPictureOpacity : 1,
            child: BookReaderPicture(
              image: image,
              filePath: controller.path,
              serial: controller.serial,
            ),
          ),
          footer: next == null || onOpenNext == null
              ? null
              : QuarkBookNextUp(
                  next: BooksController.itemFor(next),
                  series: next.series,
                  onOpen: (_) => onOpenNext(next),
                  coverBuilder: (context, _) => BookCoverImage(
                    path: next.path,
                    serial: next.deviceSerial,
                  ),
                ),
        ),
      ),
    );
  }
}
