/// Which occurrences of a repeating calendar event a move, edit, or delete
/// applies to (#3215, #4818).
///
/// The names match the `scope` parameter accepted by the calendar occurrence
/// and move endpoints (`one`, `following`, `all`).
enum CalendarSeriesScope {
  /// Only the targeted occurrence.
  one,

  /// The targeted occurrence and every occurrence after it.
  following,

  /// Every occurrence in the series.
  all,
}
