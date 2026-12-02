import 'dart:convert';

import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Asks the Quark which photos it already holds, by content hash (#4161).
class PhotoHashesService with AuthenticatedService {
  PhotoHashesService._();

  /// The shared service.
  static final PhotoHashesService instance = PhotoHashesService._();

  /// The most hashes the Quark answers about in one request.
  static const int maxHashesPerRequest = 1000;

  /// The subset of [hashes] the signed-in account can already read on the
  /// Quark. Each hash is a SHA-256 in lowercase hex, at most
  /// [maxHashesPerRequest] of them.
  ///
  /// A hash left out means the Quark does not know it yet, which is not the
  /// same as not holding the photo: only photos it has indexed can match.
  ///
  /// api: POST /api/v0/photos/known-hashes
  static Future<Set<String>> knownHashes(List<String> hashes) async {
    if (hashes.isEmpty) return const {};
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('/api/v0/photos/known-hashes'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'hashes': hashes}),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'check which photos are known');
    }
    final body = jsonDecode(response.body);
    final known = body is Map<String, dynamic> ? body['known'] : null;
    return {
      if (known is List)
        for (final hash in known)
          if (hash is String) hash,
    };
  }
}
