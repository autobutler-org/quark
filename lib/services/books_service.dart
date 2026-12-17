import 'dart:convert';

import 'package:quark/models/book.dart';
import 'package:quark/models/book_details.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookKindFilter, BookStatusFilter;

/// The books API: `GET /api/v0/books`, every PDF and EPUB on every managed
/// drive that the signed-in user can read, with its title, authors and the
/// user's reading progress (#1678, #3712, #4886).
///
/// [Book.deviceSerial] is empty for a book on the internal drive.
///
/// It also answers one book's details for About this book (#4896), and
/// marks a book finished or unread for the signed-in reader, through the
/// reading API (#4847, #4891).
class BooksService with AuthenticatedService {
  BooksService._();
  static final BooksService instance = BooksService._();

  /// Lists every book in the order [sort], sorted by the Quark, narrowed by
  /// [filters]' search, reading state and kind (#4892). [BookFilters.drive]
  /// is the caller's to apply; the API has no drive filter.
  ///
  /// api: GET /api/v0/books
  static Future<List<Book>> list(
    BookSort sort, [
    BookFilters filters = const BookFilters(),
  ]) async {
    final status = switch (filters.status) {
      BookStatusFilter.all => null,
      BookStatusFilter.unread => 'unread',
      BookStatusFilter.reading => 'reading',
      BookStatusFilter.finished => 'finished',
    };
    final format = switch (filters.kind) {
      BookKindFilter.all => null,
      BookKindFilter.epub => 'epub',
      BookKindFilter.pdf => 'pdf',
    };
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '/api/v0/books',
        queryParameters: {
          'sort': sort.id,
          if (filters.query.isNotEmpty) 'q': filters.query,
          'status': ?status,
          'format': ?format,
        },
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'list books');
    }
    final decoded = jsonDecode(response.body);
    return [
      for (final json
          in (decoded is List ? decoded : const <Object?>[])
              .whereType<Map<String, dynamic>>())
        Book.fromJson(json),
    ];
  }

  /// What the Quark knows about [book] past the listing, for About this
  /// book (#4896): its publication, description, and when the signed-in
  /// reader started and finished it. Null when the Quark has not read the
  /// book yet, as while a drive's first scan runs.
  ///
  /// api: GET /api/v0/books/details
  static Future<BookDetails?> details(Book book) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '/api/v0/books/details',
        queryParameters: {
          'path': book.path,
          if (book.deviceSerial.isNotEmpty) 'serial': book.deviceSerial,
        },
      ),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'get a book\'s details');
    }
    final decoded = jsonDecode(response.body);
    return BookDetails.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// Marks [book] finished, or unread, for the signed-in reader. Unread
  /// forgets the reader's place in it too.
  ///
  /// api: PUT /api/v0/reading/finished
  static Future<void> setFinished(Book book, {required bool finished}) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '/api/v0/reading/finished'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': book.path,
        'deviceSerial': book.deviceSerial,
        'finished': finished,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'set a book finished');
    }
  }
}
