/// One line of a track's lyrics, as [MusicLyricsView] shows it.
class MusicLyricLine {
  /// Creates a line sung at [time], or [Duration.zero] when the lyrics carry
  /// no times.
  const MusicLyricLine({required this.text, this.time = Duration.zero});

  /// When the line starts, from the track's start. Ignored unless the
  /// lyrics are synced.
  final Duration time;

  /// The line, empty for a pause between verses.
  final String text;
}
