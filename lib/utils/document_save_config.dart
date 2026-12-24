/// Timing of the document editor's saves (#5389).
abstract final class DocumentSaveConfig {
  /// How long after the last edit auto-save runs.
  static const Duration autoSaveDelay = Duration(seconds: 2);

  /// The longest the first retry of a failed save waits. Doubles with each
  /// failure up to [retryMax].
  static const Duration retryInitial = Duration(seconds: 1);

  /// The longest any retry waits.
  static const Duration retryMax = Duration(seconds: 60);
}
