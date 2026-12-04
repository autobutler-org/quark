/// How far out a photo library is zoomed, from one tile per year to the full
/// grid under day headers.
///
/// A pinch that brings the fingers together moves toward [years], and one
/// that spreads them moves toward [days]. See `PhotoZoomView`.
enum PhotoZoomLevel {
  /// One cover tile per year, with its count: `PhotoYearsView`.
  years,

  /// One row of small tiles per month: `PhotoMonthsView`.
  months,

  /// Every photo in the grid, under a header for each day: `PhotoGrid`.
  days;

  /// The level one step further out, or null from [years].
  PhotoZoomLevel? get zoomedOut => switch (this) {
    days => months,
    months => years,
    years => null,
  };

  /// The level one step further in, or null from [days].
  PhotoZoomLevel? get zoomedIn => switch (this) {
    years => months,
    months => days,
    days => null,
  };
}
