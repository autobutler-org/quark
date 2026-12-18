/// Optional per-account reading goals stored on `/settings/me` (#4919):
/// a daily goal in minutes (`1..maxDailyMinutes`) and a yearly goal in books
/// (`1..maxYearlyBooks`), both `null` (off) until set.
class ReadingGoals {
  /// Creates reading goals where `null` means that goal is turned off.
  const ReadingGoals({this.dailyMinutes, this.yearlyBooks});

  /// JSON key for the daily reading goal in minutes.
  static const dailyMinutesKey = 'readingDailyGoalMinutes';

  /// JSON key for the yearly reading goal in books.
  static const yearlyBooksKey = 'readingYearlyGoalBooks';

  /// Longest daily goal accepted by the Quark (24 hours).
  static const int maxDailyMinutes = 1440;

  /// Highest yearly books goal accepted by the Quark.
  static const int maxYearlyBooks = 1000;

  /// Daily reading goal in minutes, or `null` when off.
  final int? dailyMinutes;

  /// Yearly reading goal in books, or `null` when off.
  final int? yearlyBooks;

  /// Whether at least one goal is turned on.
  bool get hasAny => dailyMinutes != null || yearlyBooks != null;

  /// Reads goals from a `/settings/me` JSON object, treating missing, null, or
  /// non-positive values as off.
  factory ReadingGoals.fromSettings(Map<String, dynamic> settings) =>
      ReadingGoals(
        dailyMinutes: _positiveInt(settings[dailyMinutesKey]),
        yearlyBooks: _positiveInt(settings[yearlyBooksKey]),
      );

  static int? _positiveInt(Object? raw) => raw is int && raw > 0 ? raw : null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReadingGoals &&
          other.dailyMinutes == dailyMinutes &&
          other.yearlyBooks == yearlyBooks;

  @override
  int get hashCode => Object.hash(dailyMinutes, yearlyBooks);
}
