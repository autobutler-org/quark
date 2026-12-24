/// Configuration constants for keeping books on this device and syncing their
/// reading positions back to the Quark (#4920).
abstract final class BookOfflineConfig {
  /// Subdirectory under the app's private support directory holding all
  /// account-scoped offline book bundles and indexes.
  static const String directoryName = 'offline_books';

  /// Schema version stored in `index.json` and `meta.json`.
  static const int formatVersion = 1;

  /// Default soft storage cap for saved books (2 GiB). Exceeding it warns
  /// before starting a new download rather than silently evicting kept books.
  static const int defaultStorageLimitBytes = 2 * 1024 * 1024 * 1024;

  /// Minimum free space that must remain on the device after downloading a
  /// book (200 MiB).
  static const int minFreeDiskHeadroomBytes = 200 * 1024 * 1024;

  /// Books at or above this size (10 MiB) prompt before downloading over
  /// mobile data.
  static const int meteredConfirmBytes = 10 * 1024 * 1024;

  /// Maximum concurrent chapter, image part, or comic page requests per book
  /// download so the home server's decode semaphore stays responsive.
  static const int maxConcurrentParts = 2;

  /// Periodic background retry interval while pending reading positions wait
  /// to sync back to the Quark.
  static const Duration syncRetryInterval = Duration(minutes: 5);
}
