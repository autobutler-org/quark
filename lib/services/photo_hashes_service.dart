import 'dart:convert';

import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Asks the Quark which photos and videos it already holds, by content hash
/// (#4161, #4736).
class PhotoHashesService with AuthenticatedService {
  PhotoHashesService._();

  /// The shared service.
  static final PhotoHashesService instance = PhotoHashesService._();

  /// The most hashes the Quark answers about in one request.
  static const int maxHashesPerRequest = 1000;

  /// The subset of [hashes] the signed-in account can already read on the
  /// Quark (outside Trash). Each hash is a SHA-256 in lowercase hex, at most
  /// [maxHashesPerRequest] of them.
  ///
  /// A hash left out means the Quark does not hold an indexed, non-trashed
  /// copy readable by the signed-in account.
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
      throw ApiException(
        response.statusCode,
        'check which photos and videos are known',
      );
    }
    final body = jsonDecode(response.body);
    final known = body is Map<String, dynamic> ? body['known'] : null;
    return {
      if (known is List)
        for (final hash in known)
          if (hash is String) hash,
    };
  }

  /// The subset of [hashes] the signed-in account can already read on the
  /// Quark, split into requests of at most [maxHashesPerRequest] unique
  /// hashes.
  ///
  /// Uses [knownHashes] when a caller supplies a fake for tests. Throws
  /// without returning a partial answer if any request fails.
  ///
  /// api: none
  static Future<Set<String>> knownHashesBatched(
    Iterable<String> hashes, {
    Future<Set<String>> Function(List<String> hashes) knownHashes =
        PhotoHashesService.knownHashes,
  }) async {
    final unique = {
      for (final hash in hashes)
        if (hash.isNotEmpty) hash,
    }.toList();
    if (unique.isEmpty) return const {};
    final known = <String>{};
    for (var start = 0; start < unique.length; start += maxHashesPerRequest) {
      final batch = unique.skip(start).take(maxHashesPerRequest).toList();
      // The Quark answers for what it was asked, nothing more.
      known.addAll((await knownHashes(batch)).intersection(batch.toSet()));
    }
    return known;
  }
}
