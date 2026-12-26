import 'dart:convert';

import 'package:quark/models/marked_book.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// The reading annotations API, `/api/v1/reading/annotations` (#4868, #4870):
/// per-account bookmarks, highlights, and notes for one book, and the list of
/// the books that hold any (#5454).
///
/// Every mark carries a client-generated UUID so optimistic updates and retries
/// are idempotent. A refusal throws an [ApiException].
class ReadingAnnotationsService with AuthenticatedService {
  ReadingAnnotationsService._();
  static final ReadingAnnotationsService instance =
      ReadingAnnotationsService._();

  static const _path = '$apiBasePath/reading/annotations';

  /// Lists the signed-in reader's bookmarks and highlights in the book at
  /// [relPath], in reading order.
  ///
  /// api: GET /api/v1/reading/annotations
  static Future<List<ReadingAnnotation>> list(
    String relPath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: _path,
        queryParameters: {'relPath': relPath, 'deviceSerial': serial ?? ''},
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load your annotations');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map<String, dynamic>) ReadingAnnotation.fromJson(item),
    ];
  }

  /// Lists the books the signed-in reader has marked, the one marked most
  /// recently first, each with its counts (#5454).
  ///
  /// api: GET /api/v1/reading/annotations/books
  static Future<List<MarkedBook>> listMarkedBooks() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(path: '$_path/books'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load your marked books');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map<String, dynamic>) MarkedBook.fromJson(item),
    ];
  }

  /// Creates or replaces [annotation] under its client-generated UUID and
  /// returns the annotation as stored.
  ///
  /// api: PUT /api/v1/reading/annotations/{id}
  static Future<ReadingAnnotation> upsert(ReadingAnnotation annotation) async {
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '$_path/${Uri.encodeComponent(annotation.id)}'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode(annotation.toUpsertJson()),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save your annotation');
    }
    final decoded = jsonDecode(response.body);
    return decoded is Map<String, dynamic>
        ? ReadingAnnotation.fromJson(decoded)
        : annotation;
  }

  /// Deletes the signed-in reader's annotation [id] and its note.
  ///
  /// api: DELETE /api/v1/reading/annotations/{id}
  static Future<void> delete(String id) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(path: '$_path/${Uri.encodeComponent(id)}'),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'remove your annotation');
    }
  }
}
