/// Tuning and shared constants for reading a book aloud (#4912).
abstract final class ReadAloudConfig {
  /// Supported playback speeds, matching audiobooks (`0.5x` through `3.0x`).
  static const List<double> speeds = [
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
    2.5,
    3.0,
  ];

  /// Minimum allowed playback speed multiplier.
  static const double minSpeed = 0.5;

  /// Maximum allowed playback speed multiplier.
  static const double maxSpeed = 3.0;

  /// Default playback speed multiplier.
  static const double defaultSpeed = 1.0;

  /// Sleep timer durations offered in the Read Aloud sleep menu.
  static const List<Duration> sleepDurations = [
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(minutes: 60),
  ];

  /// Target upper bound on characters in one spoken sentence before soft-
  /// splitting at clause punctuation so skipping stays responsive and platform
  /// TTS limits are never exceeded.
  static const int maxSentenceChars = 350;

  /// Earliest character index at which a soft split is preferred when breaking
  /// an overly long sentence.
  static const int minSoftSplitChars = 120;

  /// Natural silence before a heading, in milliseconds.
  static const int headingPauseBeforeMs = 600;

  /// Natural silence after a heading, in milliseconds.
  static const int headingPauseAfterMs = 450;

  /// Natural silence after a paragraph's last sentence, in milliseconds.
  static const int paragraphPauseAfterMs = 250;

  /// Natural silence after a list item, in milliseconds.
  static const int listItemPauseAfterMs = 200;

  /// Silent beat inserted when skipping an unlabeled picture, in milliseconds.
  static const int silentImagePauseMs = 300;

  /// Silent beat inserted at a scene break or page break, in milliseconds.
  static const int sceneBreakPauseMs = 800;

  /// Pause between cells in a small spoken table, in milliseconds.
  static const int tableCellPauseMs = 250;

  /// Pause between rows in a small spoken table, in milliseconds.
  static const int tableRowPauseMs = 450;

  /// Pause at a chapter boundary before moving into the next chapter.
  static const Duration chapterBoundaryPause = Duration(milliseconds: 900);

  /// Maximum rows a table may have and still be read aloud cell by cell.
  static const int maxSpokenTableRows = 12;

  /// Maximum non-empty cells a table may have and still be read aloud.
  static const int maxSpokenTableCells = 40;

  /// Short sample phrase spoken when previewing a voice in the voice picker.
  static const String samplePhrase =
      'Call me Ishmael. Some years ago, I thought I would sail about a little '
      'and see the watery part of the world.';

  /// Clamps [speed] into `[minSpeed, maxSpeed]`, falling back to [defaultSpeed]
  /// when not finite.
  static double clampSpeed(double speed) {
    if (!speed.isFinite) return defaultSpeed;
    return speed.clamp(minSpeed, maxSpeed).toDouble();
  }

  /// Maps a linear playback speed (`0.5x`–`3.0x`) onto iOS
  /// `AVSpeechUtterance.rate`, where `0.5` is normal speed and values near
  /// `1.0` become unintelligible.
  static double iosSpeechRateFor(double speed) {
    final s = clampSpeed(speed);
    const points = <(double, double)>[
      (0.5, 0.35),
      (1.0, 0.50),
      (1.5, 0.58),
      (2.0, 0.65),
      (2.5, 0.72),
      (3.0, 0.78),
    ];
    for (var i = 0; i + 1 < points.length; i++) {
      final (x0, y0) = points[i];
      final (x1, y1) = points[i + 1];
      if (s <= x1) {
        final t = (s - x0) / (x1 - x0);
        return (y0 + (y1 - y0) * t).clamp(0.1, 0.85);
      }
    }
    return points.last.$2;
  }
}
