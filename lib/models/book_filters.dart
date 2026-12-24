import 'package:flutter/foundation.dart';
import 'package:quark/models/book.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookKindFilter, BookStatusFilter;

/// What the Books page narrows its library to (#4892): the search text, the
/// reading state, the kind of book and the drive.
///
/// The Quark applies [query], [status] and [kind] (`q`, `status` and
/// `format` on `GET /api/v0/books`). It has no drive filter, so [drive] is
/// applied to the listing it sends, which is the whole library, not a page.
@immutable
class BookFilters {
  /// Narrows to the books matching every one that is set.
  const BookFilters({
    this.query = '',
    this.status = BookStatusFilter.all,
    this.kind = BookKindFilter.all,
    this.drive,
    this.savedOnly = false,
  });

  /// Part of a title, an author or a series; empty for every book.
  final String query;

  /// The reading state; [BookStatusFilter.all] for any.
  final BookStatusFilter status;

  /// EPUB books or PDFs; [BookKindFilter.all] for both.
  final BookKindFilter kind;

  /// The [Book.driveId] of the drive the books are on; null for every
  /// drive.
  final String? drive;

  /// Whether to show only books saved on this device (#4920).
  final bool savedOnly;

  /// Whether the Quark has to narrow the listing: anything but [drive] and
  /// [savedOnly] set.
  bool get narrowsListing =>
      query.isNotEmpty ||
      status != BookStatusFilter.all ||
      kind != BookKindFilter.all;

  /// Whether any filter is set.
  bool get isActive => narrowsListing || drive != null || savedOnly;

  /// These filters with the ones given changed. [drive] takes a function so
  /// it can be set back to null.
  BookFilters copyWith({
    String? query,
    BookStatusFilter? status,
    BookKindFilter? kind,
    String? Function()? drive,
    bool? savedOnly,
  }) => BookFilters(
    query: query ?? this.query,
    status: status ?? this.status,
    kind: kind ?? this.kind,
    drive: drive == null ? this.drive : drive(),
    savedOnly: savedOnly ?? this.savedOnly,
  );
}
