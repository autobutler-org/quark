import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/reading_duration.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookItem, ReadingDayItem;

/// Fetches reading statistics for an inclusive `YYYY-MM-DD` range;
/// [ReadingStateService.getStats] by default.
typedef LoadReadingStatsFn =
    Future<ReadingStats> Function({required String from, required String to});

/// Clears the reader's daily reading time history;
/// [ReadingStateService.clearHistory] by default.
typedef ClearReadingHistoryFn = Future<void> Function();

/// Reads whether the reader keeps reading history;
/// [SettingsService.getMyReadingHistoryEnabled] by default.
typedef LoadKeepReadingHistoryFn = Future<bool> Function();

/// Updates whether the reader keeps reading history;
/// [SettingsService.setMyReadingHistoryEnabled] by default.
typedef SaveKeepReadingHistoryFn = Future<void> Function(bool enabled);

/// Clock provider for date-range calculations; [DateTime.now] by default.
typedef InsightsClockFn = DateTime Function();

/// State behind the Books page's Insights tab (#4918): the last 7 days of
/// reading bars, current and longest streaks, books finished this year,
/// per-book reading time, and the "Keep my reading history" / "Clear my
/// reading history" settings.
class ReadingInsightsController extends ChangeNotifier with SafeNotifier {
  /// Every service call is a parameter so tests pass fakes with an injected
  /// clock.
  ReadingInsightsController({
    this.loadStats = ReadingStateService.getStats,
    this.clearHistory = ReadingStateService.clearHistory,
    this.loadKeepHistory = SettingsService.getMyReadingHistoryEnabled,
    this.saveKeepHistory = SettingsService.setMyReadingHistoryEnabled,
    this.now = DateTime.now,
  });

  final LoadReadingStatsFn loadStats;
  final ClearReadingHistoryFn clearHistory;
  final LoadKeepReadingHistoryFn loadKeepHistory;
  final SaveKeepReadingHistoryFn saveKeepHistory;
  final InsightsClockFn now;

  ReadingStats _stats = const ReadingStats();
  List<ReadingDayItem> _weekDays = const [];
  int _weekTotalSeconds = 0;
  List<FinishedBookEntry> _finishedThisYear = const [];
  bool _keepHistory = true;
  bool _savingKeepHistory = false;
  bool _clearingHistory = false;
  bool _loaded = false;
  Object? _error;
  int _generation = 0;

  /// Whether at least one load has finished (successfully or with an error).
  bool get loaded => _loaded;

  /// The thrown object from the last failed refresh; null after a good one.
  Object? get error => _error;

  /// The last 7 local calendar days ending today, oldest first.
  List<ReadingDayItem> get weekDays => _weekDays;

  /// Total reading seconds across [weekDays].
  int get weekTotalSeconds => _weekTotalSeconds;

  /// Formatted total reading time for [weekDays], e.g. `2h 15m` or `0 min`.
  String get weekTotalLabel => formatReadingDuration(_weekTotalSeconds);

  /// Consecutive reading days ending today or yesterday.
  int get currentStreakDays => _stats.currentStreakDays;

  /// Longest consecutive run of reading days across all recorded history.
  int get longestStreakDays => _stats.longestStreakDays;

  /// Books finished during the current calendar year, most recently finished
  /// first.
  List<FinishedBookEntry> get finishedThisYear => _finishedThisYear;

  /// Whether `"Keep my reading history"` is on (default true).
  bool get keepHistory => _keepHistory;

  /// Whether a toggle save is currently in flight.
  bool get savingKeepHistory => _savingKeepHistory;

  /// Whether a clear-history request is currently in flight.
  bool get clearingHistory => _clearingHistory;

  /// Whether the reader has any reading activity to show (recorded reading
  /// days, streaks, or books finished this year). False shows the empty state.
  bool get hasReading =>
      _stats.longestStreakDays > 0 ||
      _weekTotalSeconds > 0 ||
      _stats.days.any((d) => d.seconds > 0) ||
      _stats.books.any((b) => b.seconds > 0) ||
      _finishedThisYear.isNotEmpty;

  /// Total recorded reading seconds for [book] in the fetched stats range.
  int secondsForBook(Book book) {
    final targetKey = book.key;
    for (final entry in _stats.books) {
      if (!entry.deleted && entry.key == targetKey) {
        return entry.seconds;
      }
    }
    return 0;
  }

  /// Looks up the [FinishedBookEntry] matching [item.id], or null if absent.
  FinishedBookEntry? finishedEntryFor(BookItem item) {
    for (final entry in _finishedThisYear) {
      if (entry.key == item.id) return entry;
    }
    return null;
  }

  /// Maps [finishedThisYear] into [BookItem]s for `QuarkFinishedBooksRow`,
  /// enriching author and cover availability from [libraryBooks] when known.
  List<BookItem> finishedItems(List<Book> libraryBooks) {
    final byKey = {for (final b in libraryBooks) b.key: b};
    return [for (final entry in _finishedThisYear) _finishedItem(entry, byKey)];
  }

  BookItem _finishedItem(FinishedBookEntry entry, Map<String, Book> byKey) {
    final match = byKey[entry.key];
    return BookItem(
      id: entry.key,
      title: entry.title.isNotEmpty
          ? entry.title
          : (match?.displayTitle ?? entry.name),
      author: match?.authors.join(', ') ?? '',
      isPdf: match?.isPdf ?? entry.isPdf,
      hasCover: match?.hasCover ?? false,
      progress: 1,
      finished: true,
    );
  }

  /// Fetches reading statistics (covering both this year and the last 7 days)
  /// and the `"Keep my reading history"` setting.
  Future<void> refresh() async {
    final generation = ++_generation;
    final current = now();
    final today = DateTime(current.year, current.month, current.day);
    final weekStart = today.subtract(const Duration(days: 6));
    final yearStart = DateTime(today.year);
    final fetchFrom = weekStart.isBefore(yearStart) ? weekStart : yearStart;

    try {
      final statsFuture = loadStats(
        from: formatReadingDay(fetchFrom),
        to: formatReadingDay(today),
      );
      final keepFuture = loadKeepHistory().then<bool?>(
        (value) => value,
        onError: (Object _) => null,
      );
      final stats = await statsFuture;
      final keep = await keepFuture;
      if (generation != _generation) return;
      _stats = stats;
      if (keep != null) _keepHistory = keep;
      _recompute(today);
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    _loaded = true;
    notifyListeners();
  }

  /// Turns `"Keep my reading history"` on or off and saves it to `/settings/me`.
  /// Throws on failure while keeping the previous state intact.
  Future<void> setKeepHistory(bool enabled) async {
    if (_savingKeepHistory || enabled == _keepHistory) return;
    _savingKeepHistory = true;
    notifyListeners();
    try {
      await saveKeepHistory(enabled);
      _keepHistory = enabled;
    } finally {
      _savingKeepHistory = false;
      notifyListeners();
    }
  }

  /// Clears all recorded daily reading time on the Quark and reloads stats so
  /// streaks and weekly bars reflect the cleared state immediately.
  Future<void> clearReadingHistory() async {
    if (_clearingHistory) return;
    _clearingHistory = true;
    notifyListeners();
    try {
      await clearHistory();
      _stats = ReadingStats(
        from: _stats.from,
        to: _stats.to,
        finishedBooks: _stats.finishedBooks,
      );
      final current = now();
      _recompute(DateTime(current.year, current.month, current.day));
      _error = null;
    } finally {
      _clearingHistory = false;
      notifyListeners();
    }
  }

  void _recompute(DateTime today) {
    final secondsByDay = {for (final d in _stats.days) d.day: d.seconds};
    final days = <ReadingDayItem>[];
    var weekSeconds = 0;
    for (var offset = 6; offset >= 0; offset--) {
      final date = today.subtract(Duration(days: offset));
      final key = formatReadingDay(date);
      final seconds = secondsByDay[key] ?? 0;
      weekSeconds += seconds;
      final minutes = seconds <= 0 ? 0 : math.max(1, (seconds / 60).round());
      days.add(
        ReadingDayItem(
          key: key,
          label: shortWeekdayLabel(date.weekday),
          minutes: minutes,
          isToday: offset == 0,
        ),
      );
    }
    _weekDays = List.unmodifiable(days);
    _weekTotalSeconds = weekSeconds;
    _finishedThisYear = List.unmodifiable([
      for (final f in _stats.finishedBooks)
        if (f.finishedAt == null || f.finishedAt!.toLocal().year == today.year)
          f,
    ]);
  }
}
