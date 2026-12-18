import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The pdfrx settings every PDF in the app is drawn with, driving
/// [controller]: a full-step mouse wheel, a scroll thumb that shows the page
/// number, a [QuarkLoader] while it opens, and a sentence when it cannot.
///
/// [onViewerReady] runs once the pages are laid out: the PDF reader moves to
/// the reader's saved place there (#4902). The PDF reader's view (#4903,
/// #4904) sets [layoutStrategy], [paging], [pageImageColorFilter] and
/// [backgroundColor], and turns pages from [onGeneralTap] and [onKey]; left
/// out, the pages scroll in one column with no color filter.
/// [pagePaintCallbacks], [textSelectionParams], and [buildContextMenu] wire
/// search highlights and the selection menu when used inside the full reader
/// (#4905).
///
/// Build it once per viewer, and again only when the view changes: pdfrx
/// compares its builders by identity, so fresh closures on every rebuild
/// would read as changed parameters.
PdfViewerParams pdfViewerParams(
  PdfViewerController controller, {
  PdfViewerReadyCallback? onViewerReady,
  PdfPageLayoutStrategy layoutStrategy = const SequentialPagesLayout(),
  PdfPaging? paging,
  ColorFilter? pageImageColorFilter,
  Color backgroundColor = Colors.grey,
  PdfViewerGeneralTapHandler? onGeneralTap,
  PdfViewerOnKeyCallback? onKey,
  List<PdfViewerPagePaintCallback>? pagePaintCallbacks,
  PdfTextSelectionParams? textSelectionParams,
  PdfViewerContextMenuBuilder? buildContextMenu,
}) => PdfViewerParams(
  onViewerReady: onViewerReady,
  layoutStrategy: layoutStrategy,
  paging: paging,
  pageImageColorFilter: pageImageColorFilter,
  backgroundColor: backgroundColor,
  onGeneralTap: onGeneralTap,
  onKey: onKey,
  pagePaintCallbacks: pagePaintCallbacks,
  textSelectionParams: textSelectionParams,
  buildContextMenu: buildContextMenu,
  // pdfrx's default moves a fifth of what the wheel asked for, which reads
  // as a stuck page next to any other scrolling surface.
  scrollByMouseWheel: 1,
  viewerOverlayBuilder: (_, _, _) => [
    PdfViewerScrollThumb(controller: controller),
  ],
  loadingBannerBuilder: (_, _, _) => const Center(child: QuarkLoader()),
  errorBannerBuilder: (_, error, _, _) => EmptyStateWidget(
    icon: QuarkIcons.broken_image,
    headline: Errors.message(error, 'open the file'),
  ),
);

/// A PDF already in memory, drawn by pdfrx on every platform with the app's
/// [pdfViewerParams] (#4715): a saved version in its preview, or either side
/// of a version comparison.
///
/// It has [bytes] and no path, so it offers nothing that could write to a
/// file.
class PdfBytesView extends StatefulWidget {
  /// Draws the PDF in [bytes], which came from the file called [name].
  const PdfBytesView({required this.bytes, required this.name, super.key});

  /// The PDF.
  final Uint8List bytes;

  /// The name of the file the PDF came from.
  final String name;

  @override
  State<PdfBytesView> createState() => _PdfBytesViewState();
}

class _PdfBytesViewState extends State<PdfBytesView> {
  final _controller = PdfViewerController();
  late final PdfViewerParams _params = pdfViewerParams(_controller);

  @override
  Widget build(BuildContext context) => PdfViewer.data(
    widget.bytes,
    // pdfrx knows a document by its source name, so two versions of one file
    // must not share theirs.
    sourceName: '${widget.name}#${identityHashCode(widget.bytes)}',
    controller: _controller,
    params: _params,
  );
}
