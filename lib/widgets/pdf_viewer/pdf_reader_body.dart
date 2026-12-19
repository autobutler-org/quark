import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/widgets/book_reader/book_resume_notice.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The PDF reader's surface (#4902, #4905): [viewer], the pages, inside a
/// [QuarkBookTapRegion] that shows and hides the bars as the book reader's
/// does, with the "picked up where you left off" note over the top while
/// [reader] has one, a [QuarkBookBackChip] ("Back to page…") after any jump,
/// and while [showScrubber] is true a [QuarkBookScrubber] along the bottom
/// that moves page by page.
///
/// [highlightMenu], a [QuarkBookHighlightMenu] for a highlight the reader
/// tapped (#4906), floats over the pages while there is one.
///
/// A loader shows until [reader] has read the saved place, so the pages
/// open there rather than jumping to it.
class PdfReaderBody extends StatelessWidget {
  /// The reader's state; the caller rebuilds this widget when it changes.
  final PdfReaderController reader;

  /// The pages.
  final Widget viewer;

  /// Called when the middle of the page is tapped.
  final VoidCallback onToggleBars;

  /// Whether the scrubber shows; it goes with the bars and hides while a
  /// panel is open.
  final bool showScrubber;

  /// Whether the "Back to page…" chip may show; hides while a panel is open.
  final bool showBackChip;

  /// Whether text is currently selected in the PDF, suppressing bar-toggle
  /// taps until the selection clears.
  final bool hasSelection;

  /// The menu for a tapped highlight, anchored over the pages; null for none.
  final Widget? highlightMenu;

  const PdfReaderBody({
    required this.reader,
    required this.viewer,
    required this.onToggleBars,
    this.showScrubber = true,
    this.showBackChip = true,
    this.hasSelection = false,
    this.highlightMenu,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    if (reader.isLoading) return const Center(child: QuarkLoader());
    final tokens = QuarkTokens.of(context);
    final notice = reader.resumeNotice;
    final backPage = reader.backPage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: QuarkBookTapRegion(
                  onCenterTap: hasSelection ? null : onToggleBars,
                  child: viewer,
                ),
              ),
              if (highlightMenu case final menu?) Positioned.fill(child: menu),
              if (notice != null)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: Center(
                    child: BookResumeNotice(
                      message: notice,
                      onDismiss: reader.dismissNotice,
                    ),
                  ),
                ),
              if (showBackChip && backPage != null)
                Positioned(
                  left: tokens.spacingMd,
                  right: tokens.spacingMd,
                  bottom: tokens.spacingMd,
                  child: Center(
                    child: QuarkBookBackChip(
                      label: 'Back to page $backPage',
                      onBack: reader.goBack,
                      onDismiss: reader.forgetJumps,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (showScrubber && reader.pageCount > 1)
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.card,
              border: Border(top: BorderSide(color: tokens.border)),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
              child: QuarkBookScrubber(
                progress: reader.scrubberPosition,
                chapterStarts: reader.pageStarts,
                chapterNames: reader.pageNames,
                stepNoun: 'page',
                showTicks: false,
                onSeek: reader.goToFraction,
                onChapterSelected: reader.goToPageIndex,
              ),
            ),
          ),
      ],
    );
  }
}
