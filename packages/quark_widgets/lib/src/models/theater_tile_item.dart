/// One film or show on a `TheaterGrid`, as its `TheaterPosterTile` shows it.
class TheaterTileItem {
  /// Creates the tile data for the title [title].
  const TheaterTileItem({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.watched = false,
    this.progress,
  });

  /// Stable identity, used in the tile's key and handed back on open.
  final String id;

  /// The film's or show's title.
  final String title;

  /// A second line under the title, such as the year or "3 seasons"; empty
  /// for none.
  final String subtitle;

  /// Whether the person has watched it all. A watched tile shows no bar.
  final bool watched;

  /// How far through it the person is, from 0 to 1: of a film's running
  /// time, or of a show's episodes. Null when they have not started it.
  final double? progress;
}
