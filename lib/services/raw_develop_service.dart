import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/photo_disk_cache.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Saved RAW development recipe state returned by `GET /api/v1/photos/edit/raw-develop`.
typedef RawDevelopState = ({
  RawDevelopRecipe recipe,
  bool hasRecipe,
  String decoder,
});

/// Automatic RAW development suggestion returned by `POST /api/v1/photos/edit/raw-develop/auto`.
typedef RawDevelopAutoResult = ({RawDevelopRecipe recipe, String source});

/// Exported full-size JPEG copy returned by `POST /api/v1/photos/edit/raw-develop/export`.
typedef RawDevelopExportResult = ({String relPath, String source});

/// Calls `/api/v1/photos/edit/raw-develop*` to read and store non-destructive
/// camera RAW development recipes, render sensor-developed previews, compute
/// deterministic Auto settings, and export full-size JPEG copies (#4208).
class RawDevelopService with AuthenticatedService {
  static final RawDevelopService _instance = RawDevelopService._();
  RawDevelopService._();

  /// The shared service instance.
  static RawDevelopService get instance => _instance;

  /// api: none
  static Uri _apiUri(String path, [Map<String, String>? query]) =>
      apiBaseUri.replace(path: '$apiBasePath$path', queryParameters: query);

  /// Reads the stored non-destructive development recipe for the RAW photo at
  /// [relPath] and reports which decoder is active on the Quark.
  ///
  /// api: GET /api/v1/photos/edit/raw-develop
  static Future<RawDevelopState> getState(
    String relPath, {
    String? serial,
  }) async {
    final uri = _apiUri('/photos/edit/raw-develop', {
      'relPath': relPath,
      if (serial != null && serial.trim().isNotEmpty) 'serial': serial.trim(),
    });
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        'Failed to load RAW development settings',
      );
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (
      recipe: RawDevelopRecipe.fromJson(
        body['recipe'] as Map<String, dynamic>? ?? const {},
      ),
      hasRecipe: body['hasRecipe'] as bool? ?? false,
      decoder: body['decoder'] as String? ?? 'preview',
    );
  }

  /// Stores (or clears, when [recipe] is identity) the non-destructive
  /// development recipe beside the RAW photo at [relPath]. The original RAW
  /// file is never modified.
  ///
  /// api: PUT /api/v1/photos/edit/raw-develop
  static Future<RawDevelopRecipe> saveRecipe(
    String relPath,
    RawDevelopRecipe recipe, {
    String? serial,
  }) async {
    final response = await instance.authenticatedPut(
      _apiUri('/photos/edit/raw-develop'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'recipe': recipe.toJson(),
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        'Failed to save RAW development recipe',
      );
    }
    await PhotoDiskCache.evict(relPath, serial: serial);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return RawDevelopRecipe.fromJson(
      body['recipe'] as Map<String, dynamic>? ?? const {},
    );
  }

  /// Draws a bounded-size developed JPEG preview of the RAW photo at [relPath]
  /// with [recipe] applied.
  ///
  /// api: POST /api/v1/photos/edit/raw-develop/preview
  static Future<Uint8List> preview(
    String relPath,
    RawDevelopRecipe recipe, {
    String? serial,
    int maxSide = 1280,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/photos/edit/raw-develop/preview'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'maxSide': maxSide,
        'recipe': recipe.toJson(),
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        response.statusCode,
        'Failed to preview RAW development',
      );
    }
    return response.bodyBytes;
  }

  /// Computes deterministic automatic development settings for the RAW photo
  /// at [relPath]. Nothing is saved.
  ///
  /// api: POST /api/v1/photos/edit/raw-develop/auto
  static Future<RawDevelopAutoResult> auto(
    String relPath, {
    String? serial,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/photos/edit/raw-develop/auto'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'relPath': relPath, 'serial': serial?.trim() ?? ''}),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        'Failed to compute automatic RAW development settings',
      );
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (
      recipe: RawDevelopRecipe.fromJson(
        body['recipe'] as Map<String, dynamic>? ?? const {},
      ),
      source: body['source'] as String? ?? 'preview',
    );
  }

  /// Renders a full-size developed JPEG copy of the RAW photo at [relPath]
  /// with [recipe] applied. The original RAW file is never modified.
  ///
  /// api: POST /api/v1/photos/edit/raw-develop/export
  static Future<RawDevelopExportResult> exportCopy(
    String relPath,
    RawDevelopRecipe recipe, {
    String? serial,
    String? destDir,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/photos/edit/raw-develop/export'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': relPath,
        'serial': serial?.trim() ?? '',
        'destDir': ?destDir,
        'recipe': recipe.toJson(),
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(
        response.statusCode,
        'Failed to export developed RAW copy',
      );
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (
      relPath: body['relPath'] as String,
      source: body['source'] as String? ?? 'preview',
    );
  }
}
