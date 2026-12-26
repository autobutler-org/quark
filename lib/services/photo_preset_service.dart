import 'dart:convert';

import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A photo an edit applies to: its drive's serial, empty for the internal
/// one, and its path on that drive.
typedef PresetPhoto = ({String serial, String relPath});

/// Calls `/api/v1/photos/presets` and `/api/v1/photos/edit/adjust/batch`:
/// the photo edit presets an account saves (#4205), and applying one to many
/// photos as a job, a preset's or pasted ones (#4197).
///
/// The Quark keeps an account's presets in one file in its home, so every
/// client signed in to the account lists the same ones.
class PhotoPresetService with AuthenticatedService {
  static final PhotoPresetService _instance = PhotoPresetService._();
  PhotoPresetService._();

  /// The one service.
  static PhotoPresetService get instance => _instance;

  /// api: none
  static Uri _apiUri(String path) =>
      apiBaseUri.replace(path: '$apiBasePath$path');

  /// The account's presets, oldest first.
  ///
  /// api: GET /api/v1/photos/presets
  static Future<List<PhotoPreset>> listPresets() async {
    final response = await instance.authenticatedGet(
      _apiUri('/photos/presets'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to load presets');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return [
      for (final preset in (body['presets'] as List? ?? const []))
        PhotoPreset.fromJson(preset as Map<String, dynamic>),
    ];
  }

  /// Saves [adjustments] as a new preset called [name]. A name another of
  /// the account's presets has is a 409.
  ///
  /// api: POST /api/v1/photos/presets
  static Future<PhotoPreset> createPreset(
    String name,
    PhotoAdjustments adjustments,
  ) async {
    final response = await instance.authenticatedPost(
      _apiUri('/photos/presets'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name, 'adjustments': adjustments.toJson()}),
    );
    if (response.statusCode != 201) {
      throw ApiException(response.statusCode, 'Failed to save the preset');
    }
    return PhotoPreset.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Renames the preset [id] to [name].
  ///
  /// api: PATCH /api/v1/photos/presets/{id}
  static Future<PhotoPreset> renamePreset(String id, String name) async {
    final response = await instance.authenticatedPatch(
      _apiUri('/photos/presets/${Uri.encodeComponent(id)}'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Failed to rename the preset');
    }
    return PhotoPreset.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }

  /// Deletes the preset [id]. Photos it was applied to keep their edit.
  ///
  /// api: DELETE /api/v1/photos/presets/{id}
  static Future<void> deletePreset(String id) async {
    final response = await instance.authenticatedDelete(
      _apiUri('/photos/presets/${Uri.encodeComponent(id)}'),
    );
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, 'Failed to delete the preset');
    }
  }

  /// Queues one job that applies [preset] to every one of [photos], over
  /// each photo with its original kept, or [asCopies]. Returns the job's id;
  /// its progress is in the jobs list.
  ///
  /// api: none
  static Future<int> applyPreset(
    PhotoPreset preset,
    List<PresetPhoto> photos, {
    bool asCopies = false,
  }) => applyAdjustments(
    preset.adjustments,
    photos,
    asCopies: asCopies,
    presetName: preset.name,
  );

  /// Queues one job that applies [adjustments] to every one of [photos], as
  /// Apply preset and Paste edits (#4197) do, over each photo with its
  /// original kept, or [asCopies]. [presetName] names the job in the jobs
  /// list; without one it reads "Edit n photos". Returns the job's id.
  ///
  /// api: POST /api/v1/photos/edit/adjust/batch
  static Future<int> applyAdjustments(
    PhotoAdjustments adjustments,
    List<PresetPhoto> photos, {
    bool asCopies = false,
    String? presetName,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/photos/edit/adjust/batch'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'photos': [
          for (final photo in photos)
            {'serial': photo.serial, 'relPath': photo.relPath},
        ],
        'mode': asCopies ? 'copy' : 'replace',
        'presetName': ?presetName,
        'adjustments': adjustments.toJson(),
      }),
    );
    if (response.statusCode != 202) {
      throw ApiException(response.statusCode, 'Failed to apply the edits');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return (body['jobId'] as num).toInt();
  }
}
