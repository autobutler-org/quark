import 'dart:convert';

import 'package:quark/models/book.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The books API: `GET /api/v0/books`, every PDF and EPUB on every managed
/// drive that the signed-in user can read, with its title, authors and the
/// user's reading progress (#1678, #3712, #4886).
///
/// [Book.deviceSerial] is empty for a book on the internal drive.
///
/// It also marks a book finished or unread for the signed-in reader, through
/// the reading API (#4847, #4891).
class BooksService with AuthenticatedService {
  BooksService._();
  static final BooksService instance = BooksService._();

  /// Lists every book in the order [sort], sorted by the Quark.
  ///
  /// api: GET /api/v0/books
  static Future<List<Book>> list(BookSort sort) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '/api/v0/books',
        queryParameters: {'sort': sort.id},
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
