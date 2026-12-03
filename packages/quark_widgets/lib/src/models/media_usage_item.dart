import 'package:flutter/foundation.dart';

/// How much space photos and videos take in one place, such as a drive, as
/// `PhotoStorageSummary` shows it (#4189).
@immutable
class MediaUsageItem {
  /// Creates the usage of [label].
  const MediaUsageItem({
    required this.id,
    required this.label,
    this.photoBytes = 0,
    this.photoCount = 0,
    this.videoBytes = 0,
    this.videoCount = 0,
  });

  /// Stable and unique among its siblings, and what keys are built from.
  final String id;

  /// Where the space is, such as "Internal storage" or a USB drive's name.
  final String label;

  /// The bytes photos take.
  final int photoBytes;

  /// How many photos there are.
  final int photoCount;

  /// The bytes videos take.
  final int videoBytes;

  /// How many videos there are.
  final int videoCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MediaUsageItem &&
          other.id == id &&
          other.label == label &&
          other.photoBytes == photoBytes &&
          other.photoCount == photoCount &&
          other.videoBytes == videoBytes &&
          other.videoCount == videoCount;

  @override
  int get hashCode =>
      Object.hash(id, label, photoBytes, photoCount, videoBytes, videoCount);
}
