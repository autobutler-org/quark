/// One episode in a `TheaterSeasonList`.
class TheaterEpisodeItem {
  /// Creates the row data for episode [number] of a season.
  const TheaterEpisodeItem({
    required this.id,
    required this.name,
    this.number = 0,
    this.title = '',
    this.watched = false,
    this.progress,
  });

  /// Stable identity, used in the row's key and handed back on open.
  final String id;

  /// The file name, shown when the episode has no [title].
  final String name;

  /// The episode's number in its season; 0 when its name gives none.
  final int number;

  /// The episode's title; empty when its name gives none.
  final String title;

  /// Whether the person has watched it all.
  final bool watched;

  /// How far through it the person is, from 0 to 1; null when they have not
  /// started it or its length is unknown. A watched episode shows no bar.
  final double? progress;

  /// The row's label: "3. Pilot", "Episode 3", or the file name.
  String get label {
    if (number <= 0) return title.isNotEmpty ? title : name;
    return title.isNotEmpty ? '$number. $title' : 'Episode $number';
  }
}
