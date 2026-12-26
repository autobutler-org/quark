import 'dart:convert';

import 'package:quark/models/known_file.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Asks the Quark which files of any type it already holds, and where, by
/// content hash (#5577). Phone backup asks about photos and videos through
/// `PhotoHashesService` instead.
class KnownFilesService with AuthenticatedService {
  KnownFilesService._();

  /// The shared service.
  static final KnownFilesService instance = KnownFilesService._();

  /// The most hashes the Quark answers about in one request.
  static const int maxHashesPerRequest = 1000;

  /// Finds the files the signed-in account can read whose content is one of
  /// [hashes], each a SHA-256 in lowercase hex, keyed by hash. Any number may
  /// be asked about: they go in requests of [maxHashesPerRequest].
  ///
  /// A hash with several files answers with one in the account's own home when
  /// there is one ([KnownFile.inHome]). A hash left out is not known yet, so
  /// the file should be sent. Throws without a partial answer if any request
  /// fails.
  ///
  /// api: POST /api/v1/files/known-hashes
  static Future<Map<String, KnownFile>> knownFiles(
    Iterable<String> hashes,
  ) async {
    final unique = hashes.toSet().toList();
    final known = <String, KnownFile>{};
    for (var start = 0; start < unique.length; start += maxHashesPerRequest) {
      final response = await instance.authenticatedPost(
        apiBaseUri.resolve('$apiBasePath/files/known-hashes'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({
          'hashes': unique.skip(start).take(maxHashesPerRequest).toList(),
        }),
      );
      if (response.statusCode != 200) {
        throw ApiException(response.statusCode, 'check which files are known');
      }
      final body = jsonDecode(response.body);
      if (body case {'known': final List<dynamic> entries}) {
        for (final entry in entries) {
          final file = KnownFile.tryParse(entry);
          if (file != null) known[file.hash] = file;
        }
      }
    }
    return known;
  }
}
