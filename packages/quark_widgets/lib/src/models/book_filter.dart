import 'package:flutter/foundation.dart';

/// Which books a library shows by how far the reader has got in them: the
/// chips of `QuarkBookFilterBar`, each with the words it shows.
enum BookStatusFilter {
  /// Every book.
  all('All'),

  /// Books the reader has not opened.
  unread('Unread'),

  /// Books the reader has opened and not finished.
  reading('Reading'),

  /// Books the reader has finished.
  finished('Finished');

  const BookStatusFilter(this.label);

  /// The chip's words.
  final String label;
}

/// Which kind of book a library shows, chosen in `QuarkBookFilterBar`'s
/// **More filters** menu, each with the words the menu shows.
enum BookKindFilter {
  /// Every kind.
  all('All kinds'),

  /// EPUB books, which the menu calls **Books**.
  epub('Books'),

  /// PDF files.
  pdf('PDFs'),

  /// Comic book archives (CBZ, CBR, CB7, CBT).
  cbz('Comics'),

  /// Audiobooks (`.m4b` files and audiobook folders).
  audiobook('Audiobooks');

  const BookKindFilter(this.label);

  /// The menu's words.
  final String label;
}

/// One drive a library's books are on, offered by `QuarkBookFilterBar`'s
/// **More filters** menu.
@immutable
class BookDrive {
  /// Describes the drive called [name], which the caller knows as [id].
  const BookDrive({required this.id, required this.name});

  /// The caller's stable name for the drive, used in keys. Unique in the
  /// list.
  final String id;

  /// What the menu calls it, such as "Built-in storage".
  final String name;

  @override
  bool operator ==(Object other) =>
      other is BookDrive && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}
