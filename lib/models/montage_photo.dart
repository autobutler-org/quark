import 'dart:typed_data';

/// A photo on the Quark that a collage or an animated GIF is made from
/// (#4190): where it is, and the name to call it by.
class MontagePhoto {
  /// Creates the photo at [relPath] on the device [serial].
  const MontagePhoto({required this.relPath, required this.name, this.serial});

  /// The photo's path on its device.
  final String relPath;

  /// The device the photo is on; null or empty for the internal drive.
  final String? serial;

  /// The file's name.
  final String name;

  /// The photo as the Quark's montage routes name it.
  Map<String, String> toJson() => {
    'relPath': relPath,
    'serial': serial?.trim() ?? '',
  };
}

/// A loaded preview of a [MontagePhoto] for an editor: the whole photo, and
/// its shape as the library shows it.
class MontagePreview {
  /// Creates the preview.
  const MontagePreview({
    required this.bytes,
    required this.aspect,
    this.rotationQuarters = 0,
  });

  /// The photo's preview, upright by its EXIF orientation but not by the
  /// user's rotation.
  final Uint8List bytes;

  /// The photo's width over its height once the user's rotation is applied.
  final double aspect;

  /// The user's rotation, in quarter turns clockwise, for the editor to apply
  /// to [bytes].
  final int rotationQuarters;
}

/// A collage or animated GIF the Quark saved (#4190).
class MontageResult {
  /// Creates the result.
  const MontageResult({
    required this.relPath,
    this.serial,
    this.skipped = const [],
  });

  /// Reads the Quark's answer.
  factory MontageResult.fromJson(Map<String, dynamic> json) => MontageResult(
    relPath: json['relPath'] as String,
    serial: json['serial'] as String?,
    skipped: [
      for (final photo in (json['skipped'] as List<dynamic>? ?? const []))
        ((photo as Map<String, dynamic>)['relPath'] as String).split('/').last,
    ],
  );

  /// The new file's path on its device.
  final String relPath;

  /// The device it is on.
  final String? serial;

  /// The names of the photos the Quark could not open, left out.
  final List<String> skipped;

  /// The new file's name.
  String get name => relPath.split('/').last;
}
