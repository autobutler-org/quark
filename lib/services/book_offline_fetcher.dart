import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/models/book.dart';
import 'package:quark/models/comic_manifest.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/book_offline_download_manager.dart';
import 'package:quark/services/comic_reader_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';

/// Authenticated HTTP fetchers feeding [BookOfflineDownloadManager] (#4920):
/// raw manifest/chapter/part bytes for reflowable books, byte-range streamed
/// PDFs, comic manifests/pages, and book covers.
class BookOfflineFetcher with AuthenticatedService {
  BookOfflineFetcher._();

  /// Shared authenticated instance.
  static final BookOfflineFetcher instance = BookOfflineFetcher._();

  /// Fetches the raw `GET /api/v1/books/manifest` JSON bytes.
  ///
  /// api: GET /api/v1/books/manifest
  static Future<Uint8List> manifestBytes(String path, {String? serial}) async {
    final response = await instance.authenticatedGet(
      _bookUri('$apiBasePath/books/manifest', path, serial),
    );
    if (response.statusCode != 200) {
      throwBookApiError(response.statusCode, response.body, 'save the book');
    }
    return response.bodyBytes;
  }

  /// Fetches the raw `GET /api/v1/books/chapter` NDJSON bytes up to
  /// [BookReaderConfig.maxChapterBytes].
  ///
  /// api: GET /api/v1/books/chapter
  static Future<Uint8List> chapterBytes(
    String path,
    int index, {
    String? serial,
  }) async {
    final response = await instance.authenticatedSend(
      http.Request(
        'GET',
        _bookUri('$apiBasePath/books/chapter', path, serial, {
          'index': '$index',
        }),
      ),
    );
    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      throwBookApiError(response.statusCode, body, 'save the book');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      bytes.add(chunk);
      if (bytes.length > BookReaderConfig.maxChapterBytes) {
        throw Exception('Chapter is larger than the reader reads');
      }
    }
    return bytes.takeBytes();
  }

  /// Fetches the raw bytes of one raster picture inside a reflowable book.
  ///
  /// api: GET /api/v1/books/part
  static Future<Uint8List> partBytes(
    String path,
    String part, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      _bookUri('$apiBasePath/books/part', path, serial, {'part': part}),
    );
    if (response.statusCode != 200) {
      throwBookApiError(response.statusCode, response.body, 'save the book');
    }
    return response.bodyBytes;
  }

  /// Streams a PDF directly from `GET /api/v1/files/download`, requesting a
  /// `Range` header when [offset] > 0 to resume an interrupted download.
  ///
  /// api: GET /api/v1/files/download
  static Future<BookOfflineByteStream> pdfStream(
    String path, {
    String? serial,
    int offset = 0,
  }) async {
    final request = http.Request(
      'GET',
      FilesService.downloadUrl(path, serial: serial),
    );
    if (offset > 0) {
      request.headers['Range'] = 'bytes=$offset-';
    }
    final response = await instance.authenticatedSend(request);
    final status = response.statusCode;
    if (status != 200 && status != 206) {
      final body = await response.stream.bytesToString();
      throwBookApiError(status, body, 'save the book');
    }
    final resumed = status == 206 && offset > 0;
    final total = _totalLengthFromResponse(
      response,
      offset: resumed ? offset : 0,
    );
    return BookOfflineByteStream(
      stream: response.stream,
      totalBytes: total,
      resumed: resumed,
    );
  }

  /// Fetches the raw `GET /api/v1/books/comic` manifest JSON bytes.
  ///
  /// api: GET /api/v1/books/comic
  static Future<Uint8List> comicManifestBytes(
    String path, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      _bookUri('$apiBasePath/books/comic', path, serial),
    );
    if (response.statusCode != 200) {
      throwBookApiError(response.statusCode, response.body, 'save the comic');
    }
    return response.bodyBytes;
  }

  /// Fetches one comic page's bytes via [ComicReaderService.pageBytes].
  ///
  /// api: GET /api/v1/books/comic/page
  static Future<Uint8List> comicPageBytes(
    String path,
    int index, {
    String? serial,
    int maxBytes = ComicManifest.defaultMaxPageBytes,
  }) => ComicReaderService.pageBytes(
    path,
    index,
    serial: serial,
    maxBytes: maxBytes,
  );

  /// Fetches a book's cover thumbnail bytes for pinning beside the saved book.
  ///
  /// api: GET /api/v1/thumbnails/{filePath}
  static Future<Uint8List?> coverBytes(Book book) async {
    final uri = FilesService.constructThumbnailUrl(
      book.path,
      serial: book.deviceSerial,
      version: book.coverVersion.isEmpty ? null : book.coverVersion,
    );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      return null;
    }
    return response.bodyBytes;
  }

  static int _totalLengthFromResponse(
    http.StreamedResponse response, {
    required int offset,
  }) {
    final contentRange = response.headers['content-range'];
    if (contentRange != null) {
      final slash = contentRange.lastIndexOf('/');
      if (slash >= 0) {
        final parsed = int.tryParse(contentRange.substring(slash + 1).trim());
        if (parsed != null && parsed > 0) return parsed;
      }
    }
    final contentLength = response.contentLength ?? 0;
    return contentLength > 0 ? offset + contentLength : 0;
  }

  static Uri _bookUri(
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
