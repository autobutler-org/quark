import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_search_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The book reader's API (#4839): an EPUB's manifest, one chapter at a time
/// as the block stream `QuarkBookView` draws, and the pictures inside it.
///
/// Every call names the book by its files-relative [path] and the drive it is
/// on, [serial], null or empty for the internal drive. A book the reader
/// cannot show throws a [BookRefusal], a book on a drive that is unplugged a
/// [DriveNotConnected], and any other refusal an [ApiException].
class BookReaderService with AuthenticatedService {
  BookReaderService._();
  static final BookReaderService instance = BookReaderService._();

  /// What the book says about itself: its title, its chapters in reading
  /// order with their sizes, and whether its pages can be shown. A protected
  /// or fixed-layout book still answers, with [BookManifest.unreadable] set.
  ///
  /// api: GET /api/v1/books/manifest
  static Future<BookManifest> manifest(String path, {String? serial}) async {
    final response = await instance.authenticatedGet(
      _uri('$apiBasePath/books/manifest', path, serial),
    );
    if (response.statusCode != 200) {
      throwBookApiError(response.statusCode, response.body, 'open a book');
    }
    final decoded = jsonDecode(response.body);
    return BookManifest.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// The blocks of the chapter at [index] in the book's reading order.
  ///
  /// The stream is read up to [BookReaderConfig.maxChapterBytes] and parsed
  /// off the UI isolate. One the Quark cut off partway has no end line and
  /// throws a [FormatException], so half a chapter is never shown as a whole
  /// one.
  ///
  /// api: GET /api/v1/books/chapter
  static Future<List<QuarkDocumentBlock>> chapter(
    String path,
    int index, {
    String? serial,
  }) async {
    final response = await instance.authenticatedSend(
      http.Request(
        'GET',
        _uri('$apiBasePath/books/chapter', path, serial, {'index': '$index'}),
      ),
    );
    final status = response.statusCode;
    if (status != 200) {
      final body = await response.stream.bytesToString();
      throwBookApiError(status, body, 'read a chapter');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      bytes.add(chunk);
      if (bytes.length > BookReaderConfig.maxChapterBytes) {
        throw Exception('Chapter is larger than the reader reads');
      }
    }
    return compute(_parseChapter, bytes.takeBytes());
  }

  /// Searches inside an EPUB for [query], continuing from [cursor] when
  /// paging through results (#4874, #4876).
  ///
  /// api: GET /api/v1/books/search
  static Future<BookSearchPage> search(
    String path,
    String query, {
    String? serial,
    String? cursor,
  }) async {
    final response = await instance.authenticatedGet(
      _uri('$apiBasePath/books/search', path, serial, {
        'q': query,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      }),
    );
    if (response.statusCode != 200) {
      throwBookApiError(response.statusCode, response.body, 'search this book');
    }
    final decoded = jsonDecode(response.body);
    return BookSearchPage.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// Where the picture [part] inside the book is fetched from. An image
  /// widget fetching it sends [authHeaders].
  ///
  /// api: GET /api/v1/books/part
  static Uri partUrl(String path, String part, {String? serial}) =>
      _uri('$apiBasePath/books/part', path, serial, {'part': part});

  /// The headers that sign a request to [partUrl] in.
  ///
  /// api: none
  static Map<String, String> get pictureHeaders => instance.authHeaders;

  static Uri _uri(
    String endpoint,
    String path,
    String? serial, [
    Map<String, String> extra = const {},
  ]) => apiBaseUri.replace(
    path: endpoint,
    queryParameters: {
      'path': path,
      if (serial != null && serial.isNotEmpty) 'serial': serial,
      ...extra,
    },
  );
}

List<QuarkDocumentBlock> _parseChapter(Uint8List bytes) =>
    QuarkDocument.parse(utf8.decode(bytes, allowMalformed: true)).blocks;
