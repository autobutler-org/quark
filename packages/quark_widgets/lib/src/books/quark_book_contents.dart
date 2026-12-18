import 'package:material_ui/material_ui.dart';

import '../models/book_contents_entry.dart';
import 'quark_book_contents/book_contents_body.dart';
import 'quark_reader_panel.dart';

/// A book's table of contents beside the page, in a [QuarkReaderPanel]: a
/// bottom sheet on a phone and a side panel on a wide screen.
///
/// Every entry in [entries] shows, nested ones indented under their parent,
/// each a large target. The entry the reader is in, from [currentChapter]
/// by [BookContentsEntry.currentIn], is marked and scrolled into view when
/// the panel opens. Tapping an entry calls [onSelect] with it; an entry that
/// points at no chapter is a plain heading. A book with no table of contents
/// says so — unless [pages] is supplied (such as PDF page thumbnails and Go to
/// page, #4905), in which case opening the panel shows [pages] straight away.
/// When both [entries] and [pages] are present, a segmented switch lets the
/// reader toggle between Contents and Pages. Nothing moves with an animation,
/// so it needs nothing for reduced motion.
///
/// Key prefixes: `book_contents_panel` on the panel, `book_contents_close`
/// on its close button, `book_contents_entry_<n>` on each entry, numbered
/// from 0 in reading order with nested entries counted,
/// `book_contents_tab_outline` and `book_contents_tab_pages` on the view
/// switch, and `book_contents_empty` on the note for a book without contents.
///
/// ```dart
/// QuarkBookContents(
///   isOpen: controller.contentsOpen,
///   page: QuarkBookView(...),
///   entries: controller.contents,
///   currentChapter: controller.currentChapter,
///   onSelect: controller.goToEntry,
///   onClose: controller.closeContents,
/// );
/// ```
class QuarkBookContents extends StatelessWidget {
  /// Creates the contents beside [page].
  const QuarkBookContents({
    required this.isOpen,
    required this.page,
    required this.entries,
    required this.currentChapter,
    required this.onSelect,
    required this.onClose,
    this.title = 'Contents',
    this.pages,
    super.key,
  });

  /// The most of a phone's height the contents take: more than the "Text
  /// and page" panel, since the page under them need not stay in view.
  static const double maxHeightFactor = 0.7;

  /// Whether the contents show.
  final bool isOpen;

  /// The page beside the contents.
  final Widget page;

  /// The book's table of contents, top-level entries first.
  final List<BookContentsEntry> entries;

  /// The chapter the reader is in, by its index in the reading order.
  final int currentChapter;

  /// Called with the entry tapped.
  final ValueChanged<BookContentsEntry> onSelect;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// The panel's heading.
  final String title;

  /// Optional companion pages view (such as `QuarkBookPageThumbnails`).
  ///
  /// When [entries] is empty, [pages] opens directly instead of the empty
  /// contents notice; when [entries] is non-empty, a switch toggles between
  /// the outline and [pages].
  final Widget? pages;

  @override
  Widget build(BuildContext context) => QuarkReaderPanel(
    isOpen: isOpen,
    page: page,
    title: title,
    onClose: onClose,
    keyPrefix: 'book_contents',
    maxHeightFactor: maxHeightFactor,
    child: BookContentsBody(
      entries: entries,
      currentChapter: currentChapter,
      onSelect: onSelect,
      pages: pages,
    ),
  );
}
