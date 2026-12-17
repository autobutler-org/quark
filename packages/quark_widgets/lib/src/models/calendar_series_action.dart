/// What a caller is about to do to a repeating calendar event (#4818).
///
/// Picks the title, body, button style, and key prefix (`calendar_<name>_*`)
/// shown by `CalendarSeriesScopeDialog`.
enum CalendarSeriesAction {
  /// Dragging or nudging an occurrence to another time.
  move,

  /// Saving changes made in the event form.
  edit,

  /// Deleting an occurrence or the series from the event form.
  delete,
}
