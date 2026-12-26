/// A track's ReplayGain values, as `GET /api/v1/music/gain` reads them from
/// its tags (#4765). Gains are in decibels, negative for a track louder than
/// the ReplayGain reference; peaks are in full scale. Each is null when the
/// file does not carry it.
class MusicGain {
  const MusicGain({
    this.trackGainDb,
    this.trackPeak,
    this.albumGainDb,
    this.albumPeak,
  });

  /// Reads `GET /api/v1/music/gain`'s `gain`.
  factory MusicGain.fromJson(Map<String, dynamic> json) => MusicGain(
    trackGainDb: (json['trackGainDb'] as num?)?.toDouble(),
    trackPeak: (json['trackPeak'] as num?)?.toDouble(),
    albumGainDb: (json['albumGainDb'] as num?)?.toDouble(),
    albumPeak: (json['albumPeak'] as num?)?.toDouble(),
  );

  /// The change that brings this track to the reference loudness.
  final double? trackGainDb;

  /// The track's peak sample.
  final double? trackPeak;

  /// The change that brings the track's album to the reference loudness.
  final double? albumGainDb;

  /// The album's peak sample.
  final double? albumPeak;
}
