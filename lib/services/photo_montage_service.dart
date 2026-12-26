import 'dart:convert';
import 'dart:ui' as ui;

import 'package:quark/models/montage_photo.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/photo_preview_service.dart';
import 'package:quark/utils/error_text.dart';

/// Makes a collage or an animated GIF from photos on the Quark (#4190).
///
/// The editors draw their previews from each photo's screen-sized preview;
/// only saving asks the Quark to render, from the originals, and the result
/// is a new file beside the first photo. The photos themselves are not
/// changed.
abstract final class PhotoMontageService {
  /// The preview an editor draws [photo] from, and its shape as the library
  /// shows it: the preview's own shape, turned by the user's rotation from
  /// the photo's metadata.
  ///
  /// Throws as [PhotoPreviewService.downloadPreviewBytes] does when the
  /// Quark has no preview.
  ///
  /// api: none
  static Future<MontagePreview> loadPreview(MontagePhoto photo) async {
    final serial = photo.serial?.isEmpty ?? true ? null : photo.serial;
    final (bytes, metadata) = await (
      PhotoPreviewService.downloadPreviewBytes(photo.relPath, serial: serial),
      FilesService.getPhotoMetadata(photo.relPath, serial: serial),
    ).wait;
    if (bytes == null) {
      throw ApiException(404, 'No preview for ${photo.relPath}');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final aspect = descriptor.width / descriptor.height;
    descriptor.dispose();
    buffer.dispose();
    final quarters = metadata.rotationQuarters % 4;
    return MontagePreview(
      bytes: bytes,
      aspect: quarters.isOdd ? 1 / aspect : aspect,
      rotationQuarters: quarters,
    );
  }

  /// Saves a collage of [tiles] as a [width] × [height] JPEG with a
  /// [border] pixels wide in [borderColor] (`#rrggbb`), beside the first
  /// tile's photo.
  ///
  /// api: POST /api/v1/photos/collage
  static Future<MontageResult> createCollage({
    required List<Map<String, Object?>> tiles,
    required int width,
    required int height,
    required int border,
    required String borderColor,
  }) => _post('$apiBasePath/photos/collage', {
    'tiles': tiles,
    'width': width,
    'height': height,
    'border': border,
    'borderColor': borderColor,
  }, 'Failed to make the collage');

  /// Saves [photos], in order, as an animated GIF showing each for
  /// [frameDelay], played forward and back when [bounce], beside the first
  /// photo.
  ///
  /// api: POST /api/v1/photos/animation
  static Future<MontageResult> createAnimation({
    required List<MontagePhoto> photos,
    required Duration frameDelay,
    required bool bounce,
  }) => _post('$apiBasePath/photos/animation', {
    'photos': [for (final photo in photos) photo.toJson()],
    'frameDelayMs': frameDelay.inMilliseconds,
    'bounce': bounce,
  }, 'Failed to make the animation');

  /// Posts [body] to [path] and reads the saved file it answers.
  ///
  /// api: none
  static Future<MontageResult> _post(
    String path,
    Map<String, Object?> body,
    String context,
  ) async {
    final response = await FilesService.instance.authenticatedPost(
      apiBaseUri.resolve(path),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );
    // A 422 is every photo, or all but one of an animation's, being one the
    // Quark cannot open.
    if (response.statusCode == 422) {
      throw const MessageException(Errors.montageNothingToOpen);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, context);
    }
    return MontageResult.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
