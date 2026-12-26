import 'dart:convert';

import 'package:quark/models/backup_status.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Asks the Quark which photos and videos it already holds, by content hash
/// (#4161, #4736, #3701).
class PhotoHashesService with AuthenticatedService {
  PhotoHashesService._();

  /// The shared service.
  static final PhotoHashesService instance = PhotoHashesService._();

  /// The most hashes the Quark answers about in one request.
  static const int maxHashesPerRequest = 1000;

  /// Checks which of [hashes] (up to [maxHashesPerRequest] 64-char lowercase
  /// hex SHA-256 hashes) are safely stored on an online drive readable by the
  /// signed-in account, which live on currently unplugged external drives,
  /// whether the server hash index pass is complete, and the current library
  /// hash epoch (#3701).
  ///
  /// api: POST /api/v1/photos/known-hashes
  static Future<BackupHashesResult> knownHashesStatus(
    List<String> hashes,
  ) async {
    if (hashes.isEmpty) return BackupHashesResult.empty;
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/photos/known-hashes'),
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
    if (body is! Map<String, dynamic>) {
      return BackupHashesResult.empty;
    }
    Set<String> stringSet(Object? raw) => {
      if (raw is List)
        for (final value in raw)
          if (value is String) value,
    };
    return BackupHashesResult(
      known: stringSet(body['known']),
      unavailable: stringSet(body['unavailable']),
      indexComplete: body['indexComplete'] as bool? ?? true,
      hashEpoch: (body['hashEpoch'] as num?)?.toInt() ?? 0,
    );
  }

  /// The subset of [hashes] the signed-in account can already read on the
  /// Quark (outside Trash). Each hash is a SHA-256 in lowercase hex, at most
  /// [maxHashesPerRequest] of them.
  ///
  /// A hash left out means the Quark does not hold an indexed, non-trashed
  /// copy readable by the signed-in account.
  ///
  /// api: none
  static Future<Set<String>> knownHashes(List<String> hashes) async =>
      (await knownHashesStatus(hashes)).known;

  /// Checks [hashes] in batches of at most [maxHashesPerRequest] unique
  /// hashes, combining `known`, `unavailable`, `indexComplete`, and
  /// `hashEpoch` across all batches (#3701).
  ///
  /// When [onProgress] is provided, calls it with `(checked, total)` before
  /// the first batch and after each completed batch so large libraries show a
  /// plain progress message instead of an indeterminate spinner.
  ///
  /// Throws without returning a partial answer if any request fails.
  ///
  /// api: none
  static Future<BackupHashesResult> knownHashesStatusBatched(
    Iterable<String> hashes, {
    Future<BackupHashesResult> Function(List<String> hashes) knownHashesStatus =
        PhotoHashesService.knownHashesStatus,
    void Function(int checked, int total)? onProgress,
  }) async {
    final unique = {
      for (final hash in hashes)
        if (hash.isNotEmpty) hash,
    }.toList();
    if (unique.isEmpty) return BackupHashesResult.empty;
    onProgress?.call(0, unique.length);
    final known = <String>{};
    final unavailable = <String>{};
    var indexComplete = true;
    var hashEpoch = 0;
    var checked = 0;
    for (var start = 0; start < unique.length; start += maxHashesPerRequest) {
      final end = start + maxHashesPerRequest < unique.length
          ? start + maxHashesPerRequest
          : unique.length;
      final batch = unique.sublist(start, end);
      final batchSet = batch.toSet();
      final answer = await knownHashesStatus(batch);
      known.addAll(answer.known.intersection(batchSet));
      unavailable.addAll(
        answer.unavailable.intersection(batchSet).difference(known),
      );
      indexComplete = indexComplete && answer.indexComplete;
      if (answer.hashEpoch > hashEpoch) hashEpoch = answer.hashEpoch;
      checked += batch.length;
      onProgress?.call(checked, unique.length);
    }
    return BackupHashesResult(
      known: known,
      unavailable: unavailable,
      indexComplete: indexComplete,
      hashEpoch: hashEpoch,
    );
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
    final res = await knownHashesStatusBatched(
      hashes,
      knownHashesStatus: (batch) async =>
          BackupHashesResult(known: await knownHashes(batch)),
    );
    return res.known;
  }
}
