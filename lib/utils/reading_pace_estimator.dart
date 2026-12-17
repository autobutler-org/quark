import 'dart:collection';

import 'package:quark/utils/book_reader_config.dart';

/// Estimates this reader's reading pace in characters per minute over recent
/// forward page turns on this device (#4851).
///
/// Any pause longer than [idleCutoff] (3 minutes by default) is treated as
/// idle time and ignored. Until at least [minSamples] active reading intervals
/// have been observed, [charactersPerMinute] falls back to
/// [defaultCharactersPerMinute] (an average adult pace). The pace stays on
/// this device and is never sent to the Quark.
class ReadingPaceEstimator {
  /// Creates a pace estimator with tuning constants from [BookReaderConfig].
  ReadingPaceEstimator({
    this.defaultCharactersPerMinute =
        BookReaderConfig.defaultCharactersPerMinute,
    this.idleCutoff = BookReaderConfig.paceIdleCutoff,
    this.minSamples = BookReaderConfig.paceMinSamples,
    this.maxSamples = BookReaderConfig.paceWindowSamples,
    this.minCharactersPerMinute = BookReaderConfig.minCharactersPerMinute,
    this.maxCharactersPerMinute = BookReaderConfig.maxCharactersPerMinute,
  }) : assert(defaultCharactersPerMinute > 0),
       assert(minSamples > 0),
       assert(maxSamples >= minSamples),
       assert(minCharactersPerMinute > 0),
       assert(maxCharactersPerMinute >= minCharactersPerMinute);

  /// Fallback reading speed in characters per minute before [hasEnoughData].
  final double defaultCharactersPerMinute;

  /// Maximum gap between turns counted as active reading.
  final Duration idleCutoff;

  /// Minimum active samples needed before switching off the default pace.
  final int minSamples;

  /// Maximum recent samples retained in the rolling window.
  final int maxSamples;

  /// Lower bound on estimated reading speed in characters per minute.
  final double minCharactersPerMinute;

  /// Upper bound on plausible reading speed in characters per minute; faster
  /// advances (such as jumping through a book) are ignored.
  final double maxCharactersPerMinute;

  final Queue<({int characters, Duration elapsed})> _samples = Queue();
  int? _lastPosition;
  DateTime? _lastAt;

  /// Number of valid active reading samples currently in the rolling window.
  int get sampleCount => _samples.length;

  /// Whether enough active reading intervals have been recorded to use the
  /// reader's own pace instead of [defaultCharactersPerMinute].
  bool get hasEnoughData => _samples.length >= minSamples;

  /// Current estimated reading speed in characters per minute.
  double get charactersPerMinute {
    if (!hasEnoughData) return defaultCharactersPerMinute;
    var totalChars = 0;
    var totalMicros = 0;
    for (final sample in _samples) {
      totalChars += sample.characters;
      totalMicros += sample.elapsed.inMicroseconds;
    }
    if (totalMicros <= 0) return defaultCharactersPerMinute;
    final minutes = totalMicros / Duration.microsecondsPerMinute;
    return (totalChars / minutes).clamp(
      minCharactersPerMinute,
      maxCharactersPerMinute,
    );
  }

  /// Records a forward reading advance of [charactersRead] over [elapsed].
  ///
  /// Returns `true` if the interval was counted as a valid reading sample, or
  /// `false` if it was ignored (non-positive characters or duration, idle gap
  /// longer than [idleCutoff], or an implausibly fast jump above
  /// [maxCharactersPerMinute]).
  bool recordAdvance({required int charactersRead, required Duration elapsed}) {
    if (charactersRead <= 0 || elapsed <= Duration.zero) return false;
    if (elapsed > idleCutoff) return false;
    final minutes = elapsed.inMicroseconds / Duration.microsecondsPerMinute;
    if (minutes <= 0) return false;
    final rate = charactersRead / minutes;
    if (rate > maxCharactersPerMinute) return false;

    _samples.addLast((characters: charactersRead, elapsed: elapsed));
    while (_samples.length > maxSamples) {
      _samples.removeFirst();
    }
    return true;
  }

  /// Records the reader's current monotonic [bookCharacterPosition] at [at],
  /// automatically computing the character delta and elapsed duration from the
  /// previous position.
  ///
  /// Backward moves and idle gaps longer than [idleCutoff] are ignored as
  /// samples while updating the anchor so the next forward turn measures
  /// cleanly.
  bool recordPosition({
    required int bookCharacterPosition,
    required DateTime at,
  }) {
    final prevPos = _lastPosition;
    final prevAt = _lastAt;
    _lastPosition = bookCharacterPosition;
    _lastAt = at;
    if (prevPos == null || prevAt == null) return false;
    final delta = bookCharacterPosition - prevPos;
    final elapsed = at.difference(prevAt);
    return recordAdvance(charactersRead: delta, elapsed: elapsed);
  }

  /// Clears the last recorded position anchor (for example after an explicit
  /// jump) while keeping the reader's learned pace samples.
  void resetAnchor() {
    _lastPosition = null;
    _lastAt = null;
  }

  /// Estimated time needed to read [remainingCharacters] at
  /// [charactersPerMinute].
  Duration timeLeft(int remainingCharacters) {
    if (remainingCharacters <= 0) return Duration.zero;
    final seconds = (remainingCharacters / charactersPerMinute) * 60;
    return Duration(seconds: seconds.round());
  }
}
