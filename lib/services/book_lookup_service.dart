import 'dart:convert';

import 'package:quark/models/book_lookup_models.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Local dictionary lookup API on the Quark (#4879).
///
/// Sends words exclusively in a `POST` JSON body to the user's own Quark so
/// nothing leaves the house and queried words never appear in URL query
/// strings or access logs.
class BookLookupService with AuthenticatedService {
  BookLookupService._();

  /// Shared service instance.
  static final BookLookupService instance = BookLookupService._();

  /// Looks up [word] in the Quark's installed local dictionary pack for [lang]
  /// (or the Quark's default installed pack when [lang] is empty).
  ///
  /// api: POST /api/v1/books/dictionary/lookup
  static Future<BookLookupResponseData> lookup({
    required String word,
    String? lang,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/books/dictionary/lookup'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'word': word,
        if (lang != null && lang.trim().isNotEmpty) 'lang': lang.trim(),
      }),
    );
    if (response.statusCode != 200) {
      throwApiError(
        response.statusCode,
        _errorMessage(response.body),
        'look up "$word"',
      );
    }
    final decoded = jsonDecode(response.body);
    return BookLookupResponseData.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// Lists the `.qdict` dictionary packs currently installed on the Quark.
  ///
  /// api: GET /api/v1/books/dictionaries
  static Future<List<BookLookupPack>> listInstalled() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.resolve('$apiBasePath/books/dictionaries'),
    );
    if (response.statusCode != 200) {
      throwApiError(
        response.statusCode,
        _errorMessage(response.body),
        'list installed dictionaries',
      );
    }
    final decoded = jsonDecode(response.body);
    final raw = decoded is Map<String, dynamic> ? decoded['packs'] : null;
    return [
      if (raw is List)
        for (final item in raw)
          if (item is Map<String, dynamic>) BookLookupPack.fromJson(item),
    ];
  }

  static String? _errorMessage(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final err = decoded['error'];
        if (err is String && err.trim().isNotEmpty) return err.trim();
        final detail = decoded['detail'];
        if (detail is String && detail.trim().isNotEmpty) return detail.trim();
      }
    } catch (_) {}
    return null;
  }
}
