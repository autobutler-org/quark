/// What an online lyrics lookup sends about one song, as
/// `LyricsLookupPanel` shows it before anything is sent.
class LyricsLookupDetails {
  /// Creates the details of one song.
  const LyricsLookupDetails({
    this.title = '',
    this.artist = '',
    this.album = '',
    this.length = Duration.zero,
  });

  /// The song title.
  final String title;

  /// The artist.
  final String artist;

  /// The album, empty when unknown.
  final String album;

  /// How long the song plays, zero when unknown.
  final Duration length;

  /// Whether there is enough to look the song up: a title and an artist.
  bool get isComplete => title.trim().isNotEmpty && artist.trim().isNotEmpty;

  /// [length] as `m:ss`, empty when unknown.
  String get lengthLabel {
    if (length <= Duration.zero) return '';
    final seconds = length.inSeconds;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}
