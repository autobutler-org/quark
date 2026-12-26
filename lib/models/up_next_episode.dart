/// The episode that follows a video in its show, as
/// `/api/v1/playback/next` gives it: the next one by season and episode
/// number in the video's TV library.
class UpNextEpisode {
  const UpNextEpisode({
    required this.relPath,
    required this.name,
    this.deviceSerial = '',
    this.show = '',
    this.season = 1,
    this.number = 0,
    this.title = '',
  });

  /// The episode's files-relative path.
  final String relPath;

  /// The file name, the last part of [relPath].
  final String name;

  /// The device the episode is on; empty for the internal drive.
  final String deviceSerial;

  /// The show's title.
  final String show;

  /// The season number; 0 is Specials.
  final int season;

  /// The episode's number in its season; 0 when its name gives none.
  final int number;

  /// The episode's title; empty when its name gives none.
  final String title;

  /// The show and the episode's place in it, "Show · S1 · E3", for the
  /// up-next card. The file name stands in for a place the name never gave.
  String get heading {
    if (number <= 0) return show.isEmpty ? name : '$show · $name';
    final place = season == 0 ? 'Special $number' : 'S$season · E$number';
    return show.isEmpty ? place : '$show · $place';
  }

  /// The `next` of the Quark's answer, or null when nothing follows.
  static UpNextEpisode? fromResponse(Map<String, dynamic> json) {
    final next = json['next'];
    if (next is! Map<String, dynamic>) return null;
    final relPath = next['relPath'] as String? ?? '';
    if (relPath.isEmpty) return null;
    return UpNextEpisode(
      relPath: relPath,
      name: next['name'] as String? ?? relPath.split('/').last,
      deviceSerial: next['deviceSerial'] as String? ?? '',
      show: next['show'] as String? ?? '',
      season: (next['season'] as num?)?.toInt() ?? 1,
      number: (next['number'] as num?)?.toInt() ?? 0,
      title: next['title'] as String? ?? '',
    );
  }
}
