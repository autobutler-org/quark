import 'package:quark/utils/file_kind.dart';

/// Which photos the editors that save through the Quark can open and save
/// over (#4163): one list, so every editor offers the same choice.
abstract final class PhotoEditFormats {
  /// The extensions of the formats the Quark can decode to edit
  /// (`photoutil.DecodeImage` in Go). Camera RAW, HEIC, AVIF and JPEG XL
  /// cannot be edited on the Quark (#4207).
  static const _editable = {
    '.jpg',
    '.jpeg',
    '.jpe',
    '.jfif',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.tif',
    '.tiff',
  };

  /// The extensions of the formats the Quark can save an edit over: the
  /// ones it encodes, JPEG and PNG. Any other photo is saved as a copy.
  static const _savesOver = {'.jpg', '.jpeg', '.jpe', '.jfif', '.png'};

  /// Whether the Quark can decode and edit the photo at [relPath].
  static bool canEdit(String relPath) =>
      _editable.contains(fileExtension(relPath));

  /// Whether an edit can be saved over the photo at [relPath], rather than
  /// only as a copy.
  static bool canSaveOver(String relPath) =>
      _savesOver.contains(fileExtension(relPath));
}
