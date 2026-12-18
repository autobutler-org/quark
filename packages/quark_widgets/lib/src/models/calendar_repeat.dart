/// How a calendar event repeats: never, a known cadence, or an unrecognized
/// schedule from a newer Quark (#4814, #4815).
///
/// Weekly keeps the first occurrence's weekday unless chosen weekdays are set,
/// monthly keeps its day of the month (skipping months without it) unless
/// [CalendarMonthlyBy] picks a weekday position, and yearly keeps the month
/// and day (with February 29 falling on February 28 in non-leap years).
/// [unknown] stands for any repeat rule this build does not understand so the
/// event still shows on its first date and cannot be saved over.
enum CalendarRepeat {
  /// A one-off event.
  none,

  /// Every day (or every N days) at the same time.
  daily,

  /// Every week (or every N weeks) on one or more weekdays.
  weekly,

  /// Every month (or every N months) on a date or weekday position.
  monthly,

  /// Every year (or every N years) on the same month and day.
  yearly,

  /// A repeat schedule from a newer Quark that this build cannot expand or
  /// edit safely.
  unknown,
}

/// How a monthly repeating event picks its day in each month (#4814, #4815).
enum CalendarMonthlyBy {
  /// The start date's day of the month, skipping months without it.
  date,

  /// The start date's ordinal weekday, such as the second Tuesday.
  weekday,

  /// The last occurrence of the start date's weekday in each month.
  lastWeekday,
}
