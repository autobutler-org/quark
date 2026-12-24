/// How a music player orders the songs in its current listening context
/// (#3000).
enum MusicQueueShuffleMode {
  /// Play songs in their original order.
  off,

  /// Play every song once in a random order, spacing out repeated artists.
  trueShuffle,

  /// Play every song once, putting less-recently-played songs earlier.
  fewerRepeats,

  /// Shuffle whole albums while keeping each album's songs in order.
  album;

  /// Plain-language label shown in the queue sheet.
  String get label => switch (this) {
    off => 'In order',
    trueShuffle => 'Shuffle',
    fewerRepeats => 'Fewer repeats',
    album => 'Shuffle albums',
  };

  /// Plain-language summary explaining what this order does.
  String get description => switch (this) {
    off => 'Play songs in their original order',
    trueShuffle => 'Mix all songs without repeating until finished',
    fewerRepeats => 'Put songs you have not heard recently first',
    album => 'Play whole albums in random order',
  };

  /// Whether any shuffle mode is active.
  bool get isOn => this != off;
}
