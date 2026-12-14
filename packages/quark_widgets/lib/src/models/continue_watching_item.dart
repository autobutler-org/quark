/// One video a person started and has not finished, as a
/// `ContinueWatchingRow` card shows it.
class ContinueWatchingItem {
  /// Creates the card data for a video [position] into its [duration].
  const ContinueWatchingItem({
    required this.id,
    required this.title,
    required this.position,
    this.duration = Duration.zero,
    this.subtitle = '',
  });

  /// Stable identity, used in the card's key and handed back on open.
  final String id;

  /// What the card is called, usually the file name.
  final String title;

  /// A second line under the title, such as the folder; empty for none.
  final String subtitle;

  /// Where playback stopped.
  final Duration position;

  /// How long the video runs; zero when the player never said.
  final Duration duration;

  /// How far through the video [position] is, from 0 to 1, or null when
  /// [duration] is unknown.
  double? get progress => duration > Duration.zero
      ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
      : null;
}
