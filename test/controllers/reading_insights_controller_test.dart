import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/reading_insights_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/utils/error_text.dart';

/// Reading insights controller (#4918): week bars, streaks, finished books
/// this year, current-book seconds, toggling history, and clearing history.
void main() {
  late DateTime clock;
  late ReadingStats stats;
  late bool keepHistory;
  late Object? statsError;
  late Object? saveError;
  late Object? clearError;
  late List<({String from, String to})> fetchedRanges;
  late List<bool> savedKeepHistory;
  late int clearCalls;

  setUp(() {
    clock = DateTime(2026, 12, 16, 14, 30);
    stats = const ReadingStats();
    keepHistory = true;
    statsError = null;
    saveError = null;
    clearError = null;
    fetchedRanges = [];
    savedKeepHistory = [];
    clearCalls = 0;
  });

  ReadingInsightsController makeController() => ReadingInsightsController(
    now: () => clock,
    loadStats: ({required from, required to}) async {
      fetchedRanges.add((from: from, to: to));
      if (statsError case final err?) throw err;
      return stats;
    },
    loadKeepHistory: () async => keepHistory,
    saveKeepHistory: (enabled) async {
      if (saveError case final err?) throw err;
      savedKeepHistory.add(enabled);
      keepHistory = enabled;
    },
    clearHistory: () async {
      if (clearError case final err?) throw err;
      clearCalls++;
    },
  );

  test('loads year-to-date stats and builds 7-day bars ending today', () async {
    stats = ReadingStats(
      from: '2026-01-01',
      to: '2026-12-16',
      days: const [
        ReadingDayTotal(day: '2026-12-10', seconds: 900),
        ReadingDayTotal(day: '2026-12-14', seconds: 1800),
        ReadingDayTotal(day: '2026-12-16', seconds: 45),
      ],
      books: const [
        ReadingBookTotal(
          relPath: 'books/dune.epub',
          title: 'Dune',
          seconds: 5400,
        ),
      ],
      currentStreakDays: 3,
      longestStreakDays: 9,
      finishedBooks: [
        FinishedBookEntry(
          relPath: 'books/hobbit.epub',
          name: 'hobbit.epub',
          title: 'The Hobbit',
          finishedAt: DateTime.utc(2026, 5, 10),
        ),
      ],
    );

    final controller = makeController();
    addTearDown(controller.dispose);
    await controller.refresh();

    expect(fetchedRanges, [(from: '2026-01-01', to: '2026-12-16')]);
    expect(controller.loaded, isTrue);
    expect(controller.hasReading, isTrue);
    expect(controller.weekDays, hasLength(7));
    expect(controller.weekDays.first.key, '2026-12-10');
    expect(controller.weekDays.first.minutes, 15);
    expect(controller.weekDays.last.key, '2026-12-16');
    expect(controller.weekDays.last.isToday, isTrue);
    // 45 seconds rounds up to a visible 1-minute bar rather than 0.
    expect(controller.weekDays.last.minutes, 1);
    expect(controller.weekTotalSeconds, 2745);
    expect(controller.weekTotalLabel, '45 min');
    expect(controller.currentStreakDays, 3);
    expect(controller.longestStreakDays, 9);
    expect(controller.finishedThisYear, hasLength(1));

    const dune = Book(path: 'books/dune.epub', fileName: 'dune.epub');
    expect(controller.secondsForBook(dune), 5400);
  });

  test(
    'spans into previous December on Jan 1-6 while keeping only current-year finished books',
    () async {
      clock = DateTime(2026, 1, 3, 9, 0);
      stats = ReadingStats(
        from: '2025-12-28',
        to: '2026-01-03',
        days: const [
          ReadingDayTotal(day: '2025-12-28', seconds: 600),
          ReadingDayTotal(day: '2026-01-02', seconds: 1200),
        ],
        finishedBooks: [
          FinishedBookEntry(
            relPath: 'books/new-year.epub',
            name: 'new-year.epub',
            title: 'New Year Book',
            finishedAt: DateTime(2026, 1, 2, 12),
          ),
          FinishedBookEntry(
            relPath: 'books/old-year.epub',
            name: 'old-year.epub',
            title: 'Last Year Book',
            finishedAt: DateTime(2025, 12, 30, 12),
          ),
        ],
      );

      final controller = makeController();
      addTearDown(controller.dispose);
      await controller.refresh();

      expect(fetchedRanges, [(from: '2025-12-28', to: '2026-01-03')]);
      expect(controller.weekDays.first.key, '2025-12-28');
      expect(controller.weekDays.first.minutes, 10);
      expect(controller.finishedThisYear.map((b) => b.title), [
        'New Year Book',
      ]);
    },
  );

  test(
    'reports empty state when there is no reading history or finished books',
    () async {
      final controller = makeController();
      addTearDown(controller.dispose);
      await controller.refresh();

      expect(controller.loaded, isTrue);
      expect(controller.hasReading, isFalse);
      expect(controller.weekTotalLabel, '0 min');
    },
  );

  test(
    'toggles Keep my reading history and preserves prior state on failure',
    () async {
      final controller = makeController();
      addTearDown(controller.dispose);
      await controller.refresh();
      expect(controller.keepHistory, isTrue);

      await controller.setKeepHistory(false);
      expect(controller.keepHistory, isFalse);
      expect(savedKeepHistory, [false]);

      saveError = const ApiException(500);
      await expectLater(
        controller.setKeepHistory(true),
        throwsA(isA<ApiException>()),
      );
      expect(controller.keepHistory, isFalse);
    },
  );

  test(
    'clearing reading history zeroes weekly bars and streaks immediately',
    () async {
      stats = const ReadingStats(
        from: '2026-01-01',
        to: '2026-12-16',
        days: [ReadingDayTotal(day: '2026-12-16', seconds: 1800)],
        books: [
          ReadingBookTotal(
            relPath: 'books/dune.epub',
            title: 'Dune',
            seconds: 1800,
          ),
        ],
        currentStreakDays: 4,
        longestStreakDays: 10,
      );

      final controller = makeController();
      addTearDown(controller.dispose);
      await controller.refresh();
      expect(controller.hasReading, isTrue);

      await controller.clearReadingHistory();
      expect(clearCalls, 1);
      expect(controller.hasReading, isFalse);
      expect(controller.weekTotalSeconds, 0);
      expect(controller.currentStreakDays, 0);
      expect(controller.longestStreakDays, 0);
    },
  );
}
