import 'package:quark/models/playback_position.dart';

/// A video the signed-in user started and has not finished, as
/// `/api/v0/playback/in-progress` lists it for the Continue watching row.
class InProgressVideo {
  const InProgressVideo({
    required this.relPath,
    required this.name,
    this.deviceSerial = '',
    this.state = const PlaybackPosition(),
  });

  /// The video's files-relative path.
  final String relPath;

  /// The file name, the last part of [relPath].
  final String name;

  /// The device the video is on; empty for the internal drive.
  final String deviceSerial;

  /// Where playback stopped and how long the video runs.
  final PlaybackPosition state;

  /// The folder holding the video, empty at the files root.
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
      );
}
