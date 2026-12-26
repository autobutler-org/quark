import 'dart:convert';

import 'package:quark/models/takeout_import.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';

/// Starts a Google Takeout import of Google Photos on the Quark (#4446).
class TakeoutImportService with AuthenticatedService {
  TakeoutImportService._();

  /// The shared service.
  static final TakeoutImportService instance = TakeoutImportService._();

  /// Whether [name] is a zip Google Takeout made: `takeout-<stamp>-001.zip`
  /// and its siblings, or a renamed `takeout-….zip`.
  static bool isTakeoutExport(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('takeout-') && lower.endsWith('.zip');
  }

  /// Queues the import of the export [archivePath] belongs to, on the drive
  /// [serial] (null or empty is the internal drive). The Quark finds the
  /// other zips of the same export beside it and imports them together into
  /// a "Google Photos" folder there.
  ///
  /// Throws an [ApiException] when the Quark refuses: 400 for a file that is
  /// not a zip, 403 when the account can't add files beside it, 404 when the
  /// zip is not there.
  ///
  /// api: POST /api/v1/photos/takeout-imports
  static Future<QueuedTakeoutImport> start(
    String archivePath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.resolve('$apiBasePath/photos/takeout-imports'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'deviceSerial': serial?.trim() ?? '',
        'archivePath': archivePath,
      }),
    );
    if (response.statusCode != 202) {
      throw ApiException(response.statusCode, 'start the Takeout import');
    }
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw Exception('Unexpected Takeout import response');
    }
    return QueuedTakeoutImport.fromJson(body);
  }
}
