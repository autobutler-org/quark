// cspell:ignore Earthsea

import 'package:flutter/foundation.dart';

import 'book_offline_state.dart';

/// Everything `QuarkBookDetails` shows about one book: what the book says
/// about itself, the file it is, and the reader's own history with it.
///
/// Every text is shown as it is given, as plain text. An empty text, a zero
/// number and a null date each mean the book does not have it, and the
/// widget leaves that field out.
@immutable
class BookDetailsItem {
  /// Describes the book called [title].
  const BookDetailsItem({
    required this.id,
    required this.title,
    this.authors = const [],
    this.series = '',
    this.seriesNumber = 0,
    this.description = '',
    this.publisher = '',
    this.published = '',
    this.language = '',
    this.pageCount = 0,
    this.isPdf = false,
    this.isAudiobook = false,
    this.size = 0,
    this.drive = '',
    this.folder = '',
    this.progress = 0,
    this.finished = false,
    this.startedAt,
    this.finishedAt,
    this.offlineState,
  });

  /// The caller's stable identity for the book, used in keys.
  final String id;

  /// The book's title, or its file name when it has none.
  final String title;

  /// Its authors, in the book's order.
  final List<String> authors;

  /// The series it belongs to; empty for none.
  final String series;

  /// Its number in [series]; 0 for none.
  final double seriesNumber;

  /// What the book says it is about, in plain text, paragraphs apart by a
  /// blank line.
  final String description;

  /// Who published it.
  final String publisher;

  /// When it was published, as the book writes it: "1971" or "1971-09-01".
  final String published;

  /// The language it is written in, already in words: "English".
  final String language;

  /// A PDF's number of pages.
  final int pageCount;

  /// Whether the file is a PDF rather than an EPUB.
  final bool isPdf;

  /// Whether the item is an audiobook rather than an EPUB or PDF.
  final bool isAudiobook;

  /// The file's size in bytes.
  final int size;

  /// The name of the drive the file is on: "Built-in storage".
  final String drive;

  /// The folder the file is in on [drive], `/`-separated; empty for the
  /// drive's top folder.
  final String folder;

  /// How far the reader has got, 0 to 1.
  final double progress;

  /// Whether the reader has finished the book.
  final bool finished;

  /// When the reader first opened the book.
  final DateTime? startedAt;

  /// When the reader finished it.
  final DateTime? finishedAt;

  /// On-device offline status for this book; null hides offline indicators.
  final BookOfflineItemState? offlineState;

  /// Whether the reader has started the book and not finished it.
  bool get started => !finished && (progress > 0 || startedAt != null);

  /// [series] with its number: "Earthsea, book 2", or the series alone.
  String get seriesLabel {
    if (series.isEmpty || seriesNumber <= 0) return series;
    final number = seriesNumber == seriesNumber.roundToDouble()
        ? seriesNumber.toInt().toString()
        : seriesNumber.toString();
    return '$series, book $number';
  }

  @override
  bool operator ==(Object other) =>
      other is BookDetailsItem &&
      other.id == id &&
      other.title == title &&
      listEquals(other.authors, authors) &&
      other.series == series &&
      other.seriesNumber == seriesNumber &&
      other.description == description &&
      other.publisher == publisher &&
      other.published == published &&
      other.language == language &&
      other.pageCount == pageCount &&
      other.isPdf == isPdf &&
      other.isAudiobook == isAudiobook &&
      other.size == size &&
      other.drive == drive &&
      other.folder == folder &&
      other.progress == progress &&
      other.finished == finished &&
      other.startedAt == startedAt &&
      other.finishedAt == finishedAt &&
      other.offlineState == offlineState;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    Object.hashAll(authors),
    series,
    seriesNumber,
    description,
    publisher,
    published,
    language,
    pageCount,
    isPdf,
    isAudiobook,
    size,
    drive,
    folder,
    progress,
    finished,
    startedAt,
    finishedAt,
    offlineState,
  );
}
