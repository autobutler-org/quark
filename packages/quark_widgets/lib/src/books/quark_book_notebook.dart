import 'package:material_ui/material_ui.dart';

import '../models/book_notebook_entry.dart';
import 'quark_book_notebook/book_notebook_body.dart';
import 'quark_reader_panel.dart';

/// A book's notebook of bookmarks, highlights, and notes beside the page, in a
/// [QuarkReaderPanel]: a bottom sheet on a phone and a side panel on a wide
/// screen (#4871).
///
/// Marks in [entries] are grouped under their chapter headings in reading
/// order and narrowed by [filter] (`All`, `Bookmarks`, `Highlights`, `Notes`).
/// Each row shows its color or bookmark marker, its truncated excerpt, and any
/// note. Tapping an anchored row calls [onSelect]; an entry marked unanchored
/// shows its notice and does not jump. A note can be edited in place
/// ([onEditNote]), a mark can be removed ([onRemove]), and the whole notebook
/// can be copied ([onCopyAll]) or saved to Files ([onSaveToFile]). Nothing
/// moves with an animation, so it needs nothing for reduced motion.
///
/// Key prefixes: `book_notebook_panel` on the panel, `book_notebook_close` on
/// its close button, `book_notebook_filter_<name>` on each filter chip
/// (`all`, `bookmarks`, `highlights`, `notes`), `book_notebook_entry_<id>` on
/// each mark row, `book_notebook_edit_<id>` and `book_notebook_remove_<id>` on
/// row actions, `book_notebook_note_field_<id>`,
/// `book_notebook_note_save_<id>`, and `book_notebook_note_cancel_<id>` while
/// editing a note in place, `book_notebook_copy_all` and
/// `book_notebook_save_file` on export buttons, `book_notebook_empty` on the
/// empty message, and `book_notebook_retry` on the error retry button.
///
/// ```dart
/// QuarkBookNotebook(
///   isOpen: controller.notebookOpen,
///   page: QuarkBookView(...),
///   entries: controller.notebookEntries,
///   filter: controller.notebookFilter,
///   onFilterChanged: controller.setNotebookFilter,
///   onSelect: (entry) => controller.goToAnnotation(entry.id),
///   onRemove: (entry) => controller.removeAnnotation(entry.id),
///   onEditNote: (entry, note) => controller.updateAnnotationNote(entry.id, note),
///   onClose: controller.closeNotebook,
///   onCopyAll: copyAll,
///   onSaveToFile: saveAsFile,
/// );
/// ```
class QuarkBookNotebook extends StatelessWidget {
  /// Creates the notebook panel beside [page].
  const QuarkBookNotebook({
    required this.isOpen,
    required this.page,
    required this.entries,
    required this.filter,
    required this.onFilterChanged,
    required this.onSelect,
    required this.onRemove,
    required this.onEditNote,
    required this.onClose,
    this.onSaveToFile,
    this.onCopyAll,
    this.isLoading = false,
    this.isSaving = false,
    this.error,
    this.onRetry,
    this.maxNoteLength = 10000,
    this.title = 'Notebook',
    super.key,
  });

  /// The most of a phone's height the notebook takes, matching
  /// `QuarkBookContents`.
  static const double maxHeightFactor = 0.7;

  /// Whether the notebook panel shows.
  final bool isOpen;

  /// The page beside the notebook.
  final Widget page;

  /// All marks in the book, sorted in reading order.
  final List<BookNotebookEntry> entries;

  /// Active filter chip (`All`, `Bookmarks`, `Highlights`, or `Notes`).
  final BookNotebookFilter filter;

  /// Called when the reader picks a different filter chip.
  final ValueChanged<BookNotebookFilter> onFilterChanged;

  /// Called when the reader taps an anchored mark row to jump to it.
  final ValueChanged<BookNotebookEntry> onSelect;

  /// Called when the reader taps Remove on a mark row.
  final ValueChanged<BookNotebookEntry> onRemove;

  /// Called with the mark and trimmed note text when an in-place note edit is
  /// saved.
  final void Function(BookNotebookEntry entry, String note) onEditNote;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  /// Called when Save as a file is tapped; null omits the button.
  final VoidCallback? onSaveToFile;

  /// Called when Copy all is tapped; null omits the button.
  final VoidCallback? onCopyAll;

  /// Whether the book's marks are still loading.
  final bool isLoading;

  /// Whether saving the exported Markdown file is currently in progress.
  final bool isSaving;

  /// Caller-supplied user-facing error text, or null when loaded cleanly.
  final String? error;

  /// Called when Retry is tapped in the error state.
  final VoidCallback? onRetry;

  /// Maximum character count accepted when editing a note in place.
  final int maxNoteLength;

  /// The panel's heading.
  final String title;

  @override
  Widget build(BuildContext context) => QuarkReaderPanel(
    isOpen: isOpen,
    page: page,
    title: title,
    onClose: onClose,
    keyPrefix: 'book_notebook',
    maxHeightFactor: maxHeightFactor,
    child: BookNotebookBody(
      entries: entries,
      filter: filter,
      onFilterChanged: onFilterChanged,
      onSelect: onSelect,
      onRemove: onRemove,
      onEditNote: onEditNote,
      onSaveToFile: onSaveToFile,
      onCopyAll: onCopyAll,
      isLoading: isLoading,
      isSaving: isSaving,
      error: error,
      onRetry: onRetry,
      maxNoteLength: maxNoteLength,
    ),
  );
}
