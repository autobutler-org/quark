/// Formatting helpers for reading insights dates and durations (#4918).
library;

/// Formats [date] in local `YYYY-MM-DD` form as `POST /api/v1/reading/time`
/// and `GET /api/v1/reading/stats` expect (#4917).
String formatReadingDay(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

/// Formats [seconds] of reading into a compact human-readable label:
/// `0 min`, `< 1 min`, `25 min`, `2h`, or `2h 15m`.
String formatReadingDuration(int seconds) {
  if (seconds <= 0) return '0 min';
  if (seconds < 60) return '< 1 min';
  final totalMinutes = seconds ~/ 60;
  final hours = totalMinutes ~/ 60;
  final minutes = totalMinutes % 60;
  if (hours == 0) return '$minutes min';
  if (minutes == 0) return '${hours}h';
  return '${hours}h ${minutes}m';
}

/// Short weekday label (Mon–Sun) for [weekday] (`DateTime.monday`..`sunday`).
String shortWeekdayLabel(int weekday) => switch (weekday) {
  DateTime.monday => 'Mon',
  DateTime.tuesday => 'Tue',
  DateTime.wednesday => 'Wed',
  DateTime.thursday => 'Thu',
  DateTime.friday => 'Fri',
  DateTime.saturday => 'Sat',
  DateTime.sunday => 'Sun',
  _ => '',
};
