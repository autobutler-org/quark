import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/comic_manifest.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The CBZ comic reader's API (#4909): a comic's manifest and bounded page
/// image streaming from `GET /api/v1/books/comic` and
/// `GET /api/v1/books/comic/page`.
class ComicReaderService with AuthenticatedService {
  ComicReaderService._();

  /// Singleton instance sharing [AuthenticatedService]'s HTTP client and auth
  /// headers.
  static final ComicReaderService instance = ComicReaderService._();

  /// Reads the CBZ comic's manifest, including natural-ordered image pages,
  /// ComicInfo.xml metadata, and default reading direction.
  ///
  /// api: GET /api/v1/books/comic
  static Future<ComicManifest> manifest(String path, {String? serial}) async {
    final response = await instance.authenticatedGet(
      _uri('$apiBasePath/books/comic', path, serial),
    );
    if (response.statusCode != 200) {
      throwBookApiError(response.statusCode, response.body, 'open a comic');
    }
    final decoded = jsonDecode(response.body);
    return ComicManifest.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// Streams one comic page's bytes while enforcing [maxBytes] BEFORE decoding.
  /// Throws [BookRefusal] with [BookRefusalCode.tooLarge] if the server or
  /// stream exceeds [maxBytes].
  ///
  /// api: GET /api/v1/books/comic/page
  static Future<Uint8List> pageBytes(
    String path,
    int index, {
    String? serial,
    int maxBytes = ComicManifest.defaultMaxPageBytes,
  }) async {
    final response = await instance.authenticatedSend(
      http.Request(
        'GET',
        _uri('$apiBasePath/books/comic/page', path, serial, {
          'index': '$index',
        }),
      ),
    );
    final status = response.statusCode;
    if (status != 200) {
      final body = await response.stream.bytesToString();
      throwBookApiError(status, body, 'load a comic page');
    }
    final declared = response.contentLength;
    if (declared != null && declared > maxBytes) {
      throw const BookRefusal(
        BookRefusalCode.tooLarge,
        'comic page exceeds size limit',
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (builder.length + chunk.length > maxBytes) {
        throw const BookRefusal(
          BookRefusalCode.tooLarge,
          'comic page exceeds size limit',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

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
