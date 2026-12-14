import 'theater_episode_item.dart';

/// One season of a show in a `TheaterSeasonList`, its episodes in order.
class TheaterSeasonItem {
  /// Creates season [number] holding [episodes].
  const TheaterSeasonItem({required this.number, required this.episodes});

  /// The season number; 0 is Specials.
  final int number;

  /// The episodes, in the order to show them.
  final List<TheaterEpisodeItem> episodes;

  /// "Season 2", or "Specials" for season 0.
  String get title => number == 0 ? 'Specials' : 'Season $number';

  /// How many of [episodes] are watched.
  int get watchedCount => episodes.where((e) => e.watched).length;
}
