import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/book_percent_locator.dart';
import 'package:quark/models/reading_state.dart';

/// The percentage place KOReader's progress sync leaves in a reading state
/// (#4922): reading its spelling, and finding the chapter and block it falls
/// in.
void main() {
  group('parse', () {
    test('reads a percentage, with and without a chapter hint', () {
      expect(
        BookPercentLocator.parse('{"progress":0.4235}'),
        const BookPercentLocator(progress: 0.4235),
      );
      expect(
        BookPercentLocator.parse('{"progress":0.4235,"chapterHint":4}'),
        const BookPercentLocator(progress: 0.4235, chapterHint: 4),
      );
      expect(
        BookPercentLocator.parse('{"progress":1}'),
        const BookPercentLocator(progress: 1),
      );
    });

    test('clamps the percentage and drops a hint it cannot use', () {
      expect(
        BookPercentLocator.parse('{"progress":1.7,"chapterHint":-1}'),
        const BookPercentLocator(progress: 1),
      );
      expect(
        BookPercentLocator.parse('{"progress":-0.2,"chapterHint":"4"}'),
        const BookPercentLocator(progress: 0),
      );
    });

    test('is null for another reader\'s spelling or a damaged locator', () {
      expect(BookPercentLocator.parse(''), isNull);
      expect(BookPercentLocator.parse('not json'), isNull);
      expect(BookPercentLocator.parse('[0.4]'), isNull);
      expect(BookPercentLocator.parse('{"progress":"0.4"}'), isNull);
      expect(BookPercentLocator.parse('{"page":12,"y":0.4}'), isNull);
      expect(
        BookPercentLocator.parse('{"chapter":3,"block":12,"offset":40}'),
        isNull,
      );
    });

    test('a percentage place is not an exact book place', () {
      expect(
        const ReadingState(locator: '{"progress":0.4235}').bookLocator,
        isNull,
      );
    });
  });

  group('chapterIn', () {
    const starts = [0.0, 0.1, 0.4, 0.8];

    test('finds the chapter and the share of it already read', () {
      final place = const BookPercentLocator(progress: 0.6).chapterIn(starts)!;
      expect(place.chapter, 2);
      expect(place.share, closeTo(0.5, 1e-9));

      final last = const BookPercentLocator(progress: 0.9).chapterIn(starts)!;
      expect(last.chapter, 3);
      expect(last.share, closeTo(0.5, 1e-9));
    });

    test('the start and the end of the book stay inside it', () {
      final first = const BookPercentLocator(progress: 0).chapterIn(starts)!;
      expect((first.chapter, first.share), (0, 0.0));
      final end = const BookPercentLocator(progress: 1).chapterIn(starts)!;
      expect(end.chapter, 3);
      expect(end.share, closeTo(1, 1e-9));
    });

    test('a hint one chapter ahead opens that chapter at its start', () {
      final place = const BookPercentLocator(
        progress: 0.39,
        chapterHint: 2,
      ).chapterIn(starts)!;
      expect((place.chapter, place.share), (2, 0.0));
    });

    test('a hint one chapter behind opens near that chapter\'s end', () {
      final place = const BookPercentLocator(
        progress: 0.41,
        chapterHint: 1,
      ).chapterIn(starts)!;
      expect(
        (place.chapter, place.share),
        (1, BookPercentLocator.endOfChapterShare),
      );
    });

    test('a hint that agrees changes nothing', () {
      final place = const BookPercentLocator(
        progress: 0.6,
        chapterHint: 2,
      ).chapterIn(starts)!;
      expect(place.chapter, 2);
      expect(place.share, closeTo(0.5, 1e-9));
    });

    test('a hint further away, or past the last chapter, is ignored', () {
      final far = const BookPercentLocator(
        progress: 0.05,
        chapterHint: 3,
      ).chapterIn(starts)!;
      expect(far.chapter, 0);
      expect(far.share, closeTo(0.5, 1e-9));

      final past = const BookPercentLocator(
        progress: 0.9,
        chapterHint: 4,
      ).chapterIn(starts)!;
      expect(past.chapter, 3);
    });

    test('a book with no chapters has no place', () {
      expect(const BookPercentLocator(progress: 0.5).chapterIn([]), isNull);
    });
  });

  group('blockAt', () {
    test('weighs blocks by their characters, not their count', () {
      // A picture, a long paragraph, a short one: half way is in the long one.
      expect(BookPercentLocator.blockAt([0, 900, 100], 0.5), 1);
      expect(BookPercentLocator.blockAt([0, 900, 100], 0.95), 2);
      expect(BookPercentLocator.blockAt([100, 100, 100, 100], 0.5), 2);
    });

    test('the start is the first block and the end is the last', () {
      expect(BookPercentLocator.blockAt([100, 100, 100], 0), 0);
      expect(BookPercentLocator.blockAt([100, 100, 100], 1), 2);
      expect(BookPercentLocator.blockAt([100, 100, 100], 4), 2);
    });

    test('counts blocks evenly when none holds characters', () {
      expect(BookPercentLocator.blockAt([0, 0, 0, 0], 0.5), 2);
      expect(BookPercentLocator.blockAt([0, 0, 0, 0], 1), 3);
    });

    test('a chapter with no blocks opens at its start', () {
      expect(BookPercentLocator.blockAt([], 0.5), 0);
    });
  });
}
