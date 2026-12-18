import 'package:flutter/foundation.dart';

import 'book_highlight_color.dart';

/// Filter applied to the marks listed in `QuarkBookNotebook` (#4871).
enum BookNotebookFilter {
  /// Show every mark in the book.
  all('All'),

  /// Show only page bookmarks.
  bookmarks('Bookmarks'),

  /// Show only passage highlights.
  highlights('Highlights'),

  /// Show every mark that carries a reader note (highlights or bookmarks).
  notes('Notes');

  const BookNotebookFilter(this.label);

  /// User-facing label for the filter chip.
  final String label;
}

/// Whether a `BookNotebookEntry` represents a page bookmark or a passage
/// highlight (#4871).
enum BookNotebookEntryKind {
  /// A page-level bookmark.
  bookmark,

  /// A highlighted passage.
  highlight,
}

/// One mark shown in `QuarkBookNotebook` (#4871): a bookmark or highlight with
/// its chapter heading, optional highlight color, excerpt, note, and edition
/// anchoring state.
@immutable
class BookNotebookEntry {
  /// Creates a notebook entry for a single mark.
  const BookNotebookEntry({
    required this.id,
    required this.kind,
    required this.chapterTitle,
    this.excerpt = '',
    this.note = '',
    this.color,
    this.locationLabel,
    this.unanchoredLabel,
  });

  /// Stable identifier of the underlying annotation.
  final String id;

  /// Whether this mark is a bookmark or a highlight.
  final BookNotebookEntryKind kind;

  /// Heading of the chapter the mark falls under.
  final String chapterTitle;

  /// Quoted passage for a highlight, or opening text at a bookmark.
  final String excerpt;

  /// Reader note attached to this mark, or empty when none.
  final String note;

  /// Highlight color for a highlight, or null for a bookmark.
  final BookHighlightColor? color;

  /// Short position label (for example `"35%"`), or null when omitted.
  final String? locationLabel;

  /// Label shown when the mark cannot be placed in this edition (for example
  /// `"not found in this edition"`), or null when the mark is reachable.
  final String? unanchoredLabel;

  /// Whether this mark carries a non-blank reader note.
  bool get hasNote => note.trim().isNotEmpty;

  /// Whether this mark could not be placed in the current edition and must not
  /// jump blindly.
  bool get isUnanchored =>
      unanchoredLabel != null && unanchoredLabel!.trim().isNotEmpty;

  /// Whether this mark belongs in the list under [filter].
  bool matchesFilter(BookNotebookFilter filter) => switch (filter) {
    BookNotebookFilter.all => true,
    BookNotebookFilter.bookmarks => kind == BookNotebookEntryKind.bookmark,
    BookNotebookFilter.highlights => kind == BookNotebookEntryKind.highlight,
    BookNotebookFilter.notes => hasNote,
  };

  @override
  bool operator ==(Object other) =>
      other is BookNotebookEntry &&
      other.id == id &&
      other.kind == kind &&
      other.chapterTitle == chapterTitle &&
      other.excerpt == excerpt &&
      other.note == note &&
      other.color == color &&
      other.locationLabel == locationLabel &&
      other.unanchoredLabel == unanchoredLabel;

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    chapterTitle,
    excerpt,
    note,
    color,
    locationLabel,
    unanchoredLabel,
  );
}
