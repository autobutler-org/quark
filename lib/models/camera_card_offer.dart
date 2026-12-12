import 'package:flutter/foundation.dart';

/// What the Quark offers to import from one camera card, from
/// `GET /api/v0/storage/devices/camera-card` (#4186).
@immutable
class CameraCardOffer {
  /// Creates an offer.
  const CameraCardOffer({
    required this.deviceSerial,
    required this.photos,
    required this.videos,
    required this.bytes,
    required this.imported,
    required this.activeJobId,
    required this.destinationSerial,
    required this.destinationPath,
  });

  /// Reads the Quark's answer.
  factory CameraCardOffer.fromJson(Map<String, dynamic> json) =>
      CameraCardOffer(
        deviceSerial: json['deviceSerial'] as String? ?? '',
        photos: (json['photos'] as num?)?.toInt() ?? 0,
        videos: (json['videos'] as num?)?.toInt() ?? 0,
        bytes: (json['bytes'] as num?)?.toInt() ?? 0,
        imported: json['imported'] as bool? ?? false,
        activeJobId: (json['activeJobId'] as num?)?.toInt() ?? 0,
        destinationSerial: json['destinationSerial'] as String? ?? '',
        destinationPath: json['destinationPath'] as String? ?? '',
      );

  /// The card's USB serial.
  final String deviceSerial;

  /// How many photos the card's DCIM folder holds.
  final int photos;

  /// How many videos it holds.
  final int videos;

  /// Their size together, in bytes.
  final int bytes;

  /// Whether the newest import from this card completed and the card has
  /// not changed since.
  final bool imported;

  /// The import pending or running from this card, 0 for none.
  final int activeJobId;

  /// The drive to offer as the destination, empty for built-in storage: the
  /// one the last import used.
  final String destinationSerial;

  /// The folder on [destinationSerial] to offer.
  final String destinationPath;
}
