/// What a music player does when it reaches the end of a track.
enum MusicRepeatMode {
  /// Stop after the last track.
  off,

  /// Go back to the first track after the last.
  all,

  /// Play the same track again.
  one;

  /// The mode a repeat button moves to when pressed: off, all, one, off.
  MusicRepeatMode get next => values[(index + 1) % values.length];
}
