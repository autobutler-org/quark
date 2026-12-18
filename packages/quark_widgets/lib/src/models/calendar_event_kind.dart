/// What kind of calendar event a stored row or draft is (#4820): an ordinary
/// event, a birthday, or an anniversary.
///
/// Birthdays and anniversaries are all-day yearly events edited in a short
/// form and labeled with an age or year count on occurrences when a starting
/// year was given.
enum CalendarEventKind {
  /// An ordinary calendar event.
  event,

  /// A birthday: stored as an all-day yearly event titled "[Name]'s birthday".
  birthday,

  /// An anniversary: stored as an all-day yearly event titled
  /// "[Name]'s anniversary".
  anniversary;

  /// The sentinel year stored in a birthday or anniversary's first date when
  /// the year was left blank (#4820): 1604 is a Gregorian leap year, so
  /// February 29 stays valid across PostgreSQL, Go, Dart, JavaScript and
  /// iCalendar without a separate column.
  static const int noYear = 1604;

  /// The earliest four-digit year accepted in the short form's Year field.
  static const int minYear = 1700;

  /// The latest four-digit year accepted in the short form's Year field.
  static const int maxYear = 9999;

  /// Whether this is a birthday or an anniversary (uses the short form).
  bool get isSpecial => this != CalendarEventKind.event;
}

/// Why the optional year entered on a birthday or anniversary draft cannot be
/// saved (#4820). The app maps each value to user-facing copy through `Errors`.
enum CalendarYearIssue {
  /// The entered text is not a four-digit year between
  /// [CalendarEventKind.minYear] and [CalendarEventKind.maxYear].
  invalid,

  /// February 29 was chosen with a year that is not a leap year.
  notLeapYear,
}
