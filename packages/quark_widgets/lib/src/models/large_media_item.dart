import 'package:flutter/foundation.dart';

/// One photo or video in the storage view's biggest items (#4189): what it
/// is, how big, when, and where.
@immutable
class LargeMediaItem {
  /// Creates an item.
  const LargeMediaItem({
    required this.id,
    required this.name,
    required this.sizeBytes,
    required this.modified,
    required this.location,
    this.isVideo = false,
  });

  /// Stable and unique across the list, and what selection and callbacks
  /// are matched on.
  final String id;

  /// The file name.
  final String name;

  /// The file's size in bytes.
  final int sizeBytes;

  /// When the file was last changed.
  final DateTime modified;

  /// The folder it is in, in plain words, such as "Camera/2024" or
  /// "USB drive · Backups".
  final String location;

  /// Whether it is a video rather than a photo.
  final bool isVideo;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LargeMediaItem &&
          other.id == id &&
          other.name == name &&
          other.sizeBytes == sizeBytes &&
          other.modified == modified &&
          other.location == location &&
          other.isVideo == isVideo;

  @override
  int get hashCode =>
      Object.hash(id, name, sizeBytes, modified, location, isVideo);
}
