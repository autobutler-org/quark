/// A cast running on a TV (#4191), as the Quark reports it to its remote.
class CastState {
  const CastState({
    required this.targetId,
    required this.targetName,
    required this.position,
    required this.count,
    required this.playing,
    required this.serial,
    required this.relPath,
  });

  /// Reads the Quark's answer.
  factory CastState.fromJson(Map<String, dynamic> json) {
    final photo = json['photo'] as Map<String, dynamic>? ?? const {};
    return CastState(
      targetId: json['targetId'] as String? ?? '',
      targetName: json['targetName'] as String? ?? '',
      position: (json['position'] as num?)?.toInt() ?? 0,
      count: (json['count'] as num?)?.toInt() ?? 0,
      playing: json['playing'] as bool? ?? false,
      serial: photo['serial'] as String? ?? '',
      relPath: photo['relPath'] as String? ?? '',
    );
  }

  /// The TV's id.
  final String targetId;

  /// What the TV calls itself.
  final String targetName;

  /// The place of the photo on the TV, zero-based.
  final int position;

  /// How many photos are being cast.
  final int count;

  /// Whether the TV moves on by itself.
  final bool playing;

  /// The device holding the photo on the TV, empty for the internal drive.
  final String serial;

  /// The path of the photo on the TV within its device's files.
  final String relPath;
}
