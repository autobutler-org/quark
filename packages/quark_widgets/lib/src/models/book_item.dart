import 'package:flutter/foundation.dart';

import 'book_offline_state.dart';

/// One book in a library: what `QuarkBookCover`, `QuarkBookGrid` and
/// `QuarkBookListRow` show for it.
///
/// [id] is the caller's stable name for the book, unique in the list; the
/// grid and the list key each book's tile with it.
@immutable
class BookItem {
  /// Describes the book called [title].
  const BookItem({
    required this.id,
    required this.title,
    this.author = '',
    this.isPdf = false,
    this.isAudiobook = false,
    this.hasCover = false,
    this.progress = 0,
    this.finished = false,
    this.drive = '',
    this.offlineState,
  });

  /// The caller's stable identity for the book, used in keys.
  final String id;

  /// The book's title, or its file name when it has none.
  final String title;

  /// Its authors, written as one line; empty when unknown.
  final String author;

  /// Whether the book is a PDF, which its cover marks with a badge.
  final bool isPdf;

  /// Whether the book is an audiobook, which its cover marks with a badge and
  /// whose progress reads in terms of listening.
  final bool isAudiobook;

  /// Whether the book has a cover image to ask the cover builder for. False
  /// draws the placeholder without asking.
  final bool hasCover;

  /// How far the reader has got, 0 to 1. Zero is not started.
  final double progress;

  /// Whether the reader has finished the book.
  final bool finished;

  /// The drive the book is on, shown in the list when the books span more
  /// than one; empty to leave it out.
  final String drive;

  /// On-device offline status for this book; null hides offline indicators
  /// (for example on web or for audiobooks).
  final BookOfflineItemState? offlineState;

  /// Whether the reader has started the book and not finished it.
  bool get started => !finished && progress > 0;

  /// How far along the book is, in words: "Finished", "45% read" (or
  /// "45% listened" for an audiobook), or empty for a book not started.
  String get progressLabel {
    if (finished) return 'Finished';
    if (!started) return '';
    // A started book never reads as 0%.
    final percent = (progress * 100).floor().clamp(1, 99);
    return isAudiobook ? '$percent% listened' : '$percent% read';
  }

  @override
  bool operator ==(Object other) =>
      other is BookItem &&
      other.id == id &&
      other.title == title &&
      other.author == author &&
      other.isPdf == isPdf &&
      other.isAudiobook == isAudiobook &&
      other.hasCover == hasCover &&
      other.progress == progress &&
      other.finished == finished &&
      other.drive == drive &&
      other.offlineState == offlineState;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    author,
    isPdf,
    isAudiobook,
    hasCover,
    progress,
    finished,
    drive,
    offlineState,
  );
}
