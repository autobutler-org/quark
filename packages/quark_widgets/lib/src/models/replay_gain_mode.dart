/// How a music player evens out loudness between tracks using the ReplayGain
/// values in their tags (#4765).
enum ReplayGainMode {
  /// Every track plays at the volume it was mastered at. The default.
  off,

  /// Each track is leveled on its own, so songs from different albums sit
  /// at about the same loudness.
  track,

  /// Each album is leveled as a whole, so a quiet song stays quieter than
  /// the loud one after it, as the album was made.
  album,

  /// Album leveling while an album plays through in order, track leveling
  /// otherwise, as when shuffling or playing a mix.
  auto;

  /// The mode stored as [name], or null for anything else.
  static ReplayGainMode? parse(Object? name) =>
      values.asNameMap()[name is String ? name : null];
}
