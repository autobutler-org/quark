import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/reading_pace_estimator.dart';

/// Unit tests for [ReadingPaceEstimator] (#4851): default adult pace with too
/// little data, ignoring idle pauses longer than 3 minutes, adapting to recent
/// page turns, and time left falling as pages turn.
void main() {
  test('uses the default adult reading pace until enough samples arrive', () {
    final estimator = ReadingPaceEstimator();
    expect(estimator.hasEnoughData, isFalse);
    expect(
      estimator.charactersPerMinute,
      BookReaderConfig.defaultCharactersPerMinute,
    );

    // 1 and 2 samples are still below BookReaderConfig.paceMinSamples (3).
    expect(
      estimator.recordAdvance(
        charactersRead: 600,
        elapsed: const Duration(minutes: 1),
      ),
      isTrue,
    );
    expect(estimator.hasEnoughData, isFalse);
    expect(
      estimator.charactersPerMinute,
      BookReaderConfig.defaultCharactersPerMinute,
    );

    expect(
      estimator.recordAdvance(
        charactersRead: 600,
        elapsed: const Duration(minutes: 1),
      ),
      isTrue,
    );
    expect(estimator.hasEnoughData, isFalse);
    expect(
      estimator.charactersPerMinute,
      BookReaderConfig.defaultCharactersPerMinute,
    );

    // 3rd sample activates the reader's own observed pace (600 chars/min).
    expect(
      estimator.recordAdvance(
        charactersRead: 600,
        elapsed: const Duration(minutes: 1),
      ),
      isTrue,
    );
    expect(estimator.hasEnoughData, isTrue);
    expect(estimator.charactersPerMinute, closeTo(600, 0.01));
  });

  test('ignores idle gaps longer than three minutes', () {
    final estimator = ReadingPaceEstimator();
    var now = DateTime(2026, 12, 17, 20, 0);
    var pos = 0;

    // Initial anchor.
    expect(
      estimator.recordPosition(bookCharacterPosition: pos, at: now),
      isFalse,
    );

    // Three turns at 1000 chars/min.
    for (var i = 0; i < 3; i++) {
      now = now.add(const Duration(minutes: 1));
      pos += 1000;
      expect(
        estimator.recordPosition(bookCharacterPosition: pos, at: now),
        isTrue,
      );
    }
    expect(estimator.charactersPerMinute, closeTo(1000, 0.01));

    // A 3 minute 1 second idle pause is ignored and does not drag down pace.
    now = now.add(const Duration(minutes: 3, seconds: 1));
    pos += 1000;
    expect(
      estimator.recordPosition(bookCharacterPosition: pos, at: now),
      isFalse,
    );
    expect(estimator.sampleCount, 3);
    expect(estimator.charactersPerMinute, closeTo(1000, 0.01));

    // A 20-minute break is also ignored, while updating the anchor so the
    // following turn measures cleanly.
    now = now.add(const Duration(minutes: 20));
    pos += 1000;
    expect(
      estimator.recordPosition(bookCharacterPosition: pos, at: now),
      isFalse,
    );

    // Next turn of 1000 chars in 1 minute is accepted from the updated anchor.
    now = now.add(const Duration(minutes: 1));
    pos += 1000;
    expect(
      estimator.recordPosition(bookCharacterPosition: pos, at: now),
      isTrue,
    );
    expect(estimator.sampleCount, 4);
    expect(estimator.charactersPerMinute, closeTo(1000, 0.01));
  });

  test('accepts a pause right at the three-minute idle cutoff', () {
    final estimator = ReadingPaceEstimator(minSamples: 1);
    expect(
      estimator.recordAdvance(
        charactersRead: 900,
        elapsed: BookReaderConfig.paceIdleCutoff,
      ),
      isTrue,
    );
    expect(estimator.charactersPerMinute, closeTo(300, 0.01));
  });

  test('ignores backward turns, zero deltas, and implausibly fast jumps', () {
    final estimator = ReadingPaceEstimator(minSamples: 1);
    final t0 = DateTime(2026, 12, 17, 10, 0);
    estimator.recordPosition(bookCharacterPosition: 2000, at: t0);

    // Backward turn.
    expect(
      estimator.recordPosition(
        bookCharacterPosition: 1000,
        at: t0.add(const Duration(seconds: 30)),
      ),
      isFalse,
    );
    // Same position.
    expect(
      estimator.recordPosition(
        bookCharacterPosition: 1000,
        at: t0.add(const Duration(seconds: 60)),
      ),
      isFalse,
    );
    // Huge jump (50,000 chars in 2 seconds -> well past maxCharactersPerMinute).
    expect(
      estimator.recordPosition(
        bookCharacterPosition: 51000,
        at: t0.add(const Duration(seconds: 62)),
      ),
      isFalse,
    );
    expect(estimator.sampleCount, 0);
    expect(
      estimator.charactersPerMinute,
      BookReaderConfig.defaultCharactersPerMinute,
    );
  });

  test('time left falls as pages turn for both chapter and book', () {
    final estimator = ReadingPaceEstimator();
    const chapterTotal = 6000;
    const bookTotal = 60000;
    var readInChapter = 0;

    Duration chapterLeft() => estimator.timeLeft(chapterTotal - readInChapter);
    Duration bookLeft() => estimator.timeLeft(bookTotal - readInChapter);

    var prevChapter = chapterLeft();
    var prevBook = bookLeft();
    expect(prevChapter, const Duration(minutes: 4));
    expect(prevBook, const Duration(minutes: 40));

    // Turn four pages of 1500 characters each at 1 min per page.
    for (var i = 0; i < 4; i++) {
      readInChapter += 1500;
      estimator.recordAdvance(
        charactersRead: 1500,
        elapsed: const Duration(minutes: 1),
      );
      final nextChapter = chapterLeft();
      final nextBook = bookLeft();
      expect(nextChapter, lessThan(prevChapter));
      expect(nextBook, lessThan(prevBook));
      prevChapter = nextChapter;
      prevBook = nextBook;
    }

    expect(chapterLeft(), Duration.zero);
    expect(bookLeft(), const Duration(minutes: 36));
  });

  test('rolling window keeps only the most recent samples', () {
    final estimator = ReadingPaceEstimator(minSamples: 2, maxSamples: 3);
    // Two slow turns at 500 cpm.
    estimator.recordAdvance(
      charactersRead: 500,
      elapsed: const Duration(minutes: 1),
    );
    estimator.recordAdvance(
      charactersRead: 500,
      elapsed: const Duration(minutes: 1),
    );
    expect(estimator.charactersPerMinute, closeTo(500, 0.01));

    // Three faster turns at 2000 cpm evict the older slow turns.
    for (var i = 0; i < 3; i++) {
      estimator.recordAdvance(
        charactersRead: 2000,
        elapsed: const Duration(minutes: 1),
      );
    }
    expect(estimator.sampleCount, 3);
    expect(estimator.charactersPerMinute, closeTo(2000, 0.01));
  });

  test(
    'resetAnchor clears the position baseline while keeping learned pace',
    () {
      final estimator = ReadingPaceEstimator(minSamples: 1);
      final t0 = DateTime(2026, 12, 17, 12, 0);
      estimator.recordPosition(bookCharacterPosition: 0, at: t0);
      estimator.recordPosition(
        bookCharacterPosition: 800,
        at: t0.add(const Duration(minutes: 1)),
      );
      expect(estimator.charactersPerMinute, closeTo(800, 0.01));

      estimator.resetAnchor();
      // First position after reset establishes a new anchor without recording.
      expect(
        estimator.recordPosition(
          bookCharacterPosition: 5000,
          at: t0.add(const Duration(minutes: 2)),
        ),
        isFalse,
      );
      expect(estimator.charactersPerMinute, closeTo(800, 0.01));
    },
  );
}
