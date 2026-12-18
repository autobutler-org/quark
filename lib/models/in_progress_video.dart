import 'package:quark/models/playback_position.dart';

/// A video or audiobook the signed-in user started and has not finished, as
/// `/api/v0/playback/in-progress` lists it for Continue watching or Continue
/// listening.
class InProgressVideo {
  const InProgressVideo({
    required this.relPath,
    required this.name,
    this.deviceSerial = '',
    this.state = const PlaybackPosition(),
    this.isFolder = false,
  });

  /// The item's files-relative path (file or audiobook folder).
  final String relPath;

  /// The display name, usually the last segment of [relPath].
  final String name;

  /// The device the item is on; empty for the internal drive.
  final String deviceSerial;

  /// Where playback stopped and how long the item runs.
  final PlaybackPosition state;

  /// Whether [relPath] is a multi-file folder audiobook rather than one file.
  final bool isFolder;

  /// The folder holding the item, empty at the files root.
  String get folder {
    final slash = relPath.lastIndexOf('/');
    return slash <= 0 ? '' : relPath.substring(0, slash);
  }

  factory InProgressVideo.fromJson(Map<String, dynamic> json) =>
      InProgressVideo(
        relPath: json['relPath'] as String? ?? '',
        name: json['name'] as String? ?? '',
        deviceSerial: json['deviceSerial'] as String? ?? '',
        state: PlaybackPosition.fromJson(json),
        isFolder: json['isFolder'] == true,
      );
}
