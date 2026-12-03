import 'package:flutter/foundation.dart';

/// A file format a photo can be exported in (#4209). [wire] is the name the
/// Quark's export API takes.
enum PhotoExportFormat {
  /// JPEG, lossy, which every device opens.
  jpeg('JPEG', 'jpeg', isLossy: true),

  /// PNG, lossless.
  png('PNG', 'png', isLossy: false),

  /// WebP.
  webp('WebP', 'webp', isLossy: true),

  /// AVIF.
  avif('AVIF', 'avif', isLossy: true),

  /// HEIC.
  heic('HEIC', 'heic', isLossy: true);

  const PhotoExportFormat(this.label, this.wire, {required this.isLossy});

  /// The format's name as a person reads it.
  final String label;

  /// The format's name in the export API.
  final String wire;

  /// Whether the format trades quality for size, which is when a quality
  /// setting means anything.
  final bool isLossy;
}

/// How much of a photo's metadata an export keeps (#4209, #4177). [wire] is
/// the name the Quark's export API takes.
enum PhotoExportMetadata {
  /// Every EXIF tag but the maker note and the embedded thumbnail.
  keepAll('Keep all', 'keep'),

  /// Everything but the GPS tags.
  removeLocation('Remove location', 'remove-location'),

  /// Everything but the GPS tags and the camera's make, model, lens and
  /// serial numbers.
  removeLocationAndCamera(
    'Remove location and camera details',
    'remove-location-camera',
  );

  const PhotoExportMetadata(this.label, this.wire);

  /// What the choice reads as.
  final String label;

  /// The policy's name in the export API.
  final String wire;
}

/// Where an export goes.
enum PhotoExportDestination {
  /// A new file beside the photo.
  beside,

  /// A new file in a folder the person picked.
  folder,

  /// Saved to the device the person is using, nothing written on the Quark.
  download,
}

/// Everything a person picks in a photo export (#4209): its size, format,
/// quality, metadata and where it goes. Immutable; change it with
/// [copyWith].
@immutable
class PhotoExportSettings {
  /// Creates settings, the defaults being the photo's own size as a JPEG at
  /// quality 90, without its location, beside the photo.
  const PhotoExportSettings({
    this.longEdge = 0,
    this.customSize = false,
    this.format = PhotoExportFormat.jpeg,
    this.quality = defaultQuality,
    this.metadata = PhotoExportMetadata.removeLocation,
    this.destination = PhotoExportDestination.beside,
  });

  /// The long edges offered as presets, in pixels.
  static const List<int> presetLongEdges = [4096, 2048, 1024];

  /// The quality a lossy export starts at.
  static const int defaultQuality = 90;

  /// The smallest long edge the Quark accepts.
  static const int minLongEdge = 16;

  /// The largest long edge the Quark accepts.
  static const int maxLongEdge = 16384;

  /// The long edge in pixels the export is scaled down to, or 0 for the
  /// photo's own size. An export never scales a photo up.
  final int longEdge;

  /// Whether [longEdge] was typed in rather than picked from
  /// [presetLongEdges].
  final bool customSize;

  /// The file format of the export.
  final PhotoExportFormat format;

  /// The quality of a lossy [format], 1 to 100.
  final int quality;

  /// How much of the photo's metadata the export keeps.
  final PhotoExportMetadata metadata;

  /// Where the export goes.
  final PhotoExportDestination destination;

  /// Whether [longEdge] is one the Quark accepts.
  bool get hasValidSize =>
      longEdge == 0 || (longEdge >= minLongEdge && longEdge <= maxLongEdge);

  /// A copy with the given fields changed.
  PhotoExportSettings copyWith({
    int? longEdge,
    bool? customSize,
    PhotoExportFormat? format,
    int? quality,
    PhotoExportMetadata? metadata,
    PhotoExportDestination? destination,
  }) => PhotoExportSettings(
    longEdge: longEdge ?? this.longEdge,
    customSize: customSize ?? this.customSize,
    format: format ?? this.format,
    quality: quality ?? this.quality,
    metadata: metadata ?? this.metadata,
    destination: destination ?? this.destination,
  );

  @override
  bool operator ==(Object other) =>
      other is PhotoExportSettings &&
      other.longEdge == longEdge &&
      other.customSize == customSize &&
      other.format == format &&
      other.quality == quality &&
      other.metadata == metadata &&
      other.destination == destination;

  @override
  int get hashCode =>
      Object.hash(longEdge, customSize, format, quality, metadata, destination);
}
