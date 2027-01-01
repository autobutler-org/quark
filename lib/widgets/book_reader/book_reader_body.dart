import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_lookup_controller.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/controllers/books_controller.dart';
import 'package:quark/controllers/read_aloud_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/read_aloud_config.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/widgets/book_reader/book_lookup_overlay.dart';
import 'package:quark/widgets/book_reader/book_reader_picture.dart';
import 'package:quark/widgets/book_reader/book_reader_refusal.dart';
import 'package:quark/widgets/book_reader/book_resume_notice.dart';
import 'package:quark/widgets/books/book_cover_image.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The book reader's surface (#4842, #4849): the disconnected state when the
/// Quark cannot be reached, [BookReaderRefusal] for a book whose pages cannot
/// be shown, and otherwise a [QuarkBookView] fed from [controller], opening at
/// the reader's saved place, inside a [QuarkBookTapRegion] that shows and
/// hides the bars, with a quiet [BookResumeNotice] when picked up from another
/// device. Pages or scrolling, the tap areas and the page animation follow the
/// reader's settings (#4864); the middle of the page always shows the bars.
///
/// The page is drawn in the reader's own text size (#4853), which already
/// starts from the device's text size, so the view does not scale it again.
///
/// After the last page, a [QuarkBookEndPanel] offers **Mark as finished**
/// (while the book is not yet finished) and **Back to Books** (#4978), with a
/// [QuarkBookNextUp] inside it when another book follows in the series
/// (#4893); [onOpenNext] opens it.
///
/// Its colors come from the theme the page builds from the reader's palette
/// (#4859); with [dimPictures], pictures are drawn a little faded into a
/// dark page, never inverted.
///
/// Moving around (#4846): while [showScrubber] is true a
/// [QuarkBookScrubber] runs along the bottom, and after a jump a
/// [QuarkBookBackChip] floats over the page with the way back. A link to
/// another place in the book jumps there; a web link goes to [onOpenLink].
///
/// Footnotes and pictures (#4877): tapping a note reference opens a
/// [QuarkBookNoteSheet] over the page without moving it, and tapping a
/// picture calls [onOpenImage].
class BookReaderBody extends StatelessWidget {
  /// The reader's state; the caller rebuilds this widget when it changes.
  final BookReaderController controller;

  /// Called when the middle of the page is tapped.
  final VoidCallback onToggleBars;

  /// Whether the scrubber shows; it goes with the bars.
  final bool showScrubber;

  /// Called with a web address the reader tapped in the book.
  final ValueChanged<String> onOpenLink;

  /// Called with a picture the reader tapped in the book.
  final ValueChanged<QuarkDocumentImage> onOpenImage;

  /// Builds an embedded picture; null uses [BookReaderPicture].
  final QuarkDocumentImageBuilder? imageBuilder;

  /// Saves the book to this device.
  final VoidCallback onDownload;

  /// Opens the book in another app; null where this device cannot.
  final VoidCallback? onOpenWith;

  /// Opens the next book in the series; null leaves it unoffered.
  final ValueChanged<Book>? onOpenNext;

  /// Whether pictures are dimmed so a white one does not glare on a dark
  /// page.
  final bool dimPictures;

  /// Marks this book finished from the end-of-book panel.
  final VoidCallback? onMarkFinished;

  /// Returns to the Books page from the end-of-book panel.
  final VoidCallback? onBackToBooks;

  /// Jumps back to this device's previous place when **Go back** is tapped on
  /// [BookResumeNotice].
  final VoidCallback? onGoBack;

  /// Dismisses [BookResumeNotice] without jumping.
  final VoidCallback? onDismissResumeNotice;

  /// Whether the reader's chrome bars are visible, which also shows visible
  /// previous and next page buttons in paged mode.
  final bool barsVisible;

  /// Whether text is currently selected in the reader, which suppresses
  /// bar-toggle taps until the selection clears.
  final bool hasSelection;

  /// Called when the reader selects or clears text in the book.
  final ValueChanged<BookSelection?>? onSelectionChanged;

  /// Builds the actions shown in `QuarkBookSelectionMenu` for an active
  /// selection.
  final List<BookSelectionAction> Function(BookSelection selection)?
  selectionActionsBuilder;

  /// Called when the reader taps Note on a highlight or its margin marker.
  final ValueChanged<BookHighlight>? onEditHighlightNote;

  /// Called when the reader taps Copy in the highlight edit menu.
  final ValueChanged<BookHighlight>? onCopyHighlight;

  /// The active reader palette used to color the reading ruler; null matches
  /// the app theme.
  final QuarkReaderPalette? palette;

  /// Coordinates the local dictionary lookup sheet when open (#4879).
  final BookLookupController? lookupController;

  /// Called when **Search in book** is tapped inside the lookup sheet.
  final ValueChanged<String>? onLookupSearchInBook;

  /// Called when **Search the web** is tapped inside the lookup sheet.
  final ValueChanged<String>? onLookupSearchWeb;

  /// Called when an admin taps **Open Settings** inside the lookup sheet.
  final VoidCallback? onLookupOpenSettings;

  /// Optional Read Aloud controller driving live highlights and the bottom bar
  /// (#4912).
  final ReadAloudController? readAloud;

  /// Opens the Read Aloud voice picker sheet; null hides the Voice button.
  final VoidCallback? onOpenReadAloudVoices;

  const BookReaderBody({
    required this.controller,
    required this.onToggleBars,
    required this.onOpenLink,
    required this.onOpenImage,
    required this.onDownload,
    this.imageBuilder,
    this.showScrubber = true,
    this.onOpenWith,
    this.onOpenNext,
    this.onMarkFinished,
    this.onBackToBooks,
    this.dimPictures = false,
    this.onGoBack,
    this.onDismissResumeNotice,
    this.barsVisible = true,
    this.hasSelection = false,
    this.onSelectionChanged,
    this.selectionActionsBuilder,
    this.onEditHighlightNote,
    this.onCopyHighlight,
    this.palette,
    this.lookupController,
    this.onLookupSearchInBook,
    this.onLookupSearchWeb,
    this.onLookupOpenSettings,
    this.readAloud,
    this.onOpenReadAloudVoices,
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
    final tokens = QuarkTokens.of(context);
    final reading =
        !controller.isLoading && error == null && controller.chapterCount > 0;
    final autoAdvance = controller.autoAdvanceActive;
    final readAloudController = readAloud;
    final readAloudActive = readAloudController?.active == true;
    final backTo = controller.backChapterName;
    final notice = controller.isLoading || error != null
        ? null
        : controller.resumeNotice;
    final openNote = controller.openNoteData;
    final pages = controller.pageNumbers;
    Widget buildInlinePicture(BuildContext context, QuarkDocumentImage image) =>
        Opacity(
          opacity: dimPictures ? ReaderConfig.dimmedPictureOpacity : 1,
          child:
              imageBuilder?.call(context, image) ??
              BookReaderPicture(
                image: image,
                filePath: controller.path,
                serial: controller.serial,
              ),
        );
    final view = QuarkBookTapRegion(
      // Only a book on screen without an active text selection hides the bar;
      // a tap while selecting or tapping a highlight leaves chrome alone.
      // While auto-advance is active, tapping anywhere on the page pauses or
      // resumes it cleanly (#4915).
      onCenterTap: controller.isLoading || error != null || hasSelection
          ? null
          : onToggleBars,
      shouldIgnoreTap: controller.view.hitTestsInteractiveMark,
      edgeFraction: ReaderConfig.tapEdgeFraction,
      onTap: reading && autoAdvance && !hasSelection
          ? controller.toggleAutoAdvancePause
          : null,
      onTapAt: reading && readAloudActive && !hasSelection
          ? (globalPos) {
              final locator = controller.view.locatorAtGlobalOffset(globalPos);
              if (locator != null) {
                unawaited(readAloudController!.jumpToLocator(locator));
              }
            }
          : null,
      child: MediaQuery.withNoTextScaling(
        child: QuarkBookView(
          // The view reads where it opens only when it is made, so each book
          // the controller opens gets a view of its own.
          key: ObjectKey(controller.manifest),
          chapterCount: controller.chapterCount,
          chapterBuilder: _chapter,
          mode: controller.readingMode,
          showPageControls: barsVisible && !autoAdvance && !readAloudActive,
          tapToTurn: !autoAdvance && !readAloudActive,
          tapLayout: controller.readerSettings.tapLayout,
          tapEdgeFraction: ReaderConfig.tapEdgeFraction,
          pageAnimation: controller.readerSettings.pageAnimation,
          style: controller.readerStyle,
          readingRuler: controller.readerSettings.readingRuler,
          palette: palette,
          isLoading: controller.isLoading,
          error: error == null ? null : Errors.message(error, 'open the book'),
          onRetry: controller.load,
          controller: controller.view,
          initialLocator: controller.startLocator,
          onLocatorChanged: controller.savePosition,
          onVisibleRangeChanged: controller.setVisibleRange,
          onPageMetricsChanged: controller.updatePageMetrics,
          onReachedEnd: controller.reachEnd,
          onChaptersNeeded: controller.keepChapters,
          onRetryChapter: controller.retryChapter,
          onLocatorTap: controller.followLink,
          onNoteTap: controller.openNote,
          onLinkTap: onOpenLink,
          onImageTap: onOpenImage,
          onSelectionChanged: onSelectionChanged,
          selectionActionsBuilder: selectionActionsBuilder,
          highlightedRange: controller.highlightedRange,
          readAloudHighlight: readAloudController?.highlight,
          highlights: controller.highlights,
          bookmarks: controller.bookmarks,
          onHighlightColorChanged: (highlight, color) =>
              controller.recolorHighlight(highlight.id, color),
          onHighlightNoteTap: onEditHighlightNote,
          onHighlightCopy: onCopyHighlight,
          onHighlightRemove: (highlight) =>
              controller.removeAnnotation(highlight.id),
          imageBuilder: buildInlinePicture,
          footer: QuarkBookEndPanel(
            finished: controller.finished,
            isMarkingFinished: controller.isMarkingFinished,
            onMarkFinished: onMarkFinished,
            onBackToBooks: onBackToBooks,
            nextUp: next == null || onOpenNext == null
                ? null
                : QuarkBookNextUp(
                    next: BooksController.itemFor(next),
                    series: next.series,
                    showHeading: false,
                    onOpen: (_) => onOpenNext(next),
                    coverBuilder: (context, _) => BookCoverImage(
                      path: next.path,
                      serial: next.deviceSerial,
                      version: next.coverVersion,
                    ),
                  ),
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final features = QuarkDisplayFeatures.of(context);
        final tabletop = features.tabletopSplitFor(
          bodyHeight: constraints.maxHeight,
          bottomInset: MediaQuery.viewInsetsOf(context).bottom,
        );
        final useTabletop =
            tabletop != null &&
            tabletop.topHeight > 0 &&
            tabletop.bottomHeight > 0;
        final verticalSplit = useTabletop
            ? null
            : features.splitFor(
                direction: Directionality.of(context),
                minSeamWidth: 0,
              );
        final startPaneWidth = verticalSplit?.paneWidth;

        Widget constrainToStartPane(Widget child) => startPaneWidth == null
            ? child
            : Align(
                alignment: AlignmentDirectional.bottomStart,
                child: SizedBox(width: startPaneWidth, child: child),
              );

        final overlays = <Widget>[
          if (reading &&
              backTo != null &&
              openNote == null &&
              !(lookupController?.isOpen ?? false) &&
              !autoAdvance &&
              !readAloudActive)
            Positioned(
              left: tokens.spacingMd,
              right: tokens.spacingMd,
              bottom: tokens.spacingMd,
              child: constrainToStartPane(
                Center(
                  child: QuarkBookBackChip(
                    label: 'Back to $backTo',
                    onBack: controller.goBack,
                    onDismiss: controller.forgetJumps,
                  ),
                ),
              ),
            ),
          if (notice != null &&
              onGoBack != null &&
              onDismissResumeNotice != null)
            Align(
              alignment: Alignment.bottomCenter,
              child: constrainToStartPane(
                BookResumeNotice(
                  message: notice.message,
                  onGoBack: onGoBack!,
                  onDismiss: onDismissResumeNotice!,
                ),
              ),
            ),
          if (reading && openNote != null)
            Positioned.fill(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      key: const ValueKey('book_note_barrier'),
                      behavior: HitTestBehavior.opaque,
                      onTap: controller.closeNote,
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: constrainToStartPane(
                      MediaQuery.withNoTextScaling(
                        child: QuarkBookNoteSheet(
                          blocks: openNote.blocks,
                          style: controller.readerStyle,
                          onClose: controller.closeNote,
                          onGoToNote: controller.goToOpenNote,
                          onLinkTap: onOpenLink,
                          onLocatorTap: controller.followLink,
                          onNoteTap: controller.openNote,
                          onImageTap: onOpenImage,
                          imageBuilder: buildInlinePicture,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (reading && lookupController != null && lookupController!.isOpen)
            Positioned.fill(
              child: constrainToStartPane(
                BookLookupOverlay(
                  controller: lookupController!,
                  style: controller.readerStyle,
                  onSearchInBook: onLookupSearchInBook,
                  onSearchWeb: onLookupSearchWeb,
                  onOpenSettings: onLookupOpenSettings,
                ),
              ),
            ),
          if (reading && autoAdvance)
            Positioned(
              left: tokens.spacingMd,
              right: tokens.spacingMd,
              bottom: tokens.spacingMd,
              child: constrainToStartPane(
                Center(
                  child: QuarkBookAutoAdvanceBar(
                    wordsPerMinute: controller.autoAdvanceWpm,
                    isPaused: controller.autoAdvancePaused,
                    onSlower: controller.canSlowDownAutoAdvance
                        ? controller.slowerAutoAdvance
                        : null,
                    onFaster: controller.canSpeedUpAutoAdvance
                        ? controller.fasterAutoAdvance
                        : null,
                    onTogglePause: controller.toggleAutoAdvancePause,
                    onStop: controller.stopAutoAdvance,
                  ),
                ),
              ),
            ),
          if (reading && readAloudActive)
            Positioned(
              left: tokens.spacingMd,
              right: tokens.spacingMd,
              bottom: tokens.spacingMd,
              child: constrainToStartPane(
                Center(
                  child: QuarkBookReadAloudBar(
                    isPlaying: readAloudController!.isPlaying,
                    speed: readAloudController.speed,
                    speeds: ReadAloudConfig.speeds,
                    sleepAfter: ReadAloudConfig.sleepDurations,
                    sleepRemaining: readAloudController.sleepRemaining,
                    sleepAtChapterEnd: readAloudController.sleepAtChapterEnd,
                    onPreviousSentence: readAloudController.canGoPrevious
                        ? () =>
                              unawaited(readAloudController.previousSentence())
                        : null,
                    onTogglePlayPause: () =>
                        unawaited(readAloudController.togglePlayPause()),
                    onNextSentence: readAloudController.canGoNext
                        ? () => unawaited(readAloudController.nextSentence())
                        : null,
                    onSpeedSelected: (s) =>
                        unawaited(readAloudController.setSpeed(s)),
                    onSleepAfter: readAloudController.setSleepAfter,
                    onSleepAtChapterEnd:
                        readAloudController.setSleepAtChapterEnd,
                    onSleepOff: readAloudController.cancelSleepTimer,
                    onOpenVoices: onOpenReadAloudVoices,
                    onStop: () => unawaited(readAloudController.stop()),
                    error: readAloudController.error,
                    onRetry: readAloudController.canRetryChapter
                        ? () => unawaited(readAloudController.retryChapter())
                        : null,
                  ),
                ),
              ),
            ),
        ];

        final bottomBars = <Widget>[
          if (reading &&
              autoAdvance &&
              controller.readingMode == BookReadingMode.paged)
            QuarkBookCountdownLine(
              progress: controller.autoAdvanceProgress,
              isPaused: controller.autoAdvancePaused,
            ),
          if (reading && showScrubber)
            DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.card,
                border: Border(top: BorderSide(color: tokens.border)),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
                child: constrainToStartPane(
                  QuarkBookScrubber(
                    progress: controller.progress,
                    chapterStarts: controller.chapterStarts,
                    chapterNames: controller.chapterNames,
                    onSeek: controller.goToFraction,
                    onChapterSelected: controller.goToChapter,
                  ),
                ),
              ),
            ),
          if (reading)
            ColoredBox(
              color: tokens.card,
              child: constrainToStartPane(
                QuarkBookFooter(
                  display: controller.readerSettings.progressDisplay,
                  currentPage: pages?.current,
                  totalPages: pages?.total,
                  progress: controller.currentProgress,
                  chapterTimeLeft: controller.chapterTimeLeft,
                  bookTimeLeft: controller.bookTimeLeft,
                  now: controller.clock(),
                  onTap: controller.cycleProgressDisplay,
                ),
              ),
            ),
        ];

        if (useTabletop) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: tabletop.topHeight,
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  tabletop.topSubScreen,
                  child: view,
                ),
              ),
              SizedBox(height: tabletop.seamHeight),
              Expanded(
                child: QuarkDisplayFeatures.scopeToSubScreen(
                  context,
                  tabletop.bottomSubScreen,
                  child: ColoredBox(
                    color:
                        controller.readerStyle.pageColor ?? tokens.background,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.translucent,
                                  onTap:
                                      controller.isLoading ||
                                          error != null ||
                                          hasSelection
                                      ? null
                                      : onToggleBars,
                                  child: const SizedBox.expand(),
                                ),
                              ),
                              ...overlays,
                            ],
                          ),
                        ),
                        ...bottomBars,
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: view),
                  ...overlays,
                ],
              ),
            ),
            ...bottomBars,
          ],
        );
      },
    );
  }
}
