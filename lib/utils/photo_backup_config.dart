/// Tuning values for the photo backup check (#3569).
class PhotoBackupConfig {
  const PhotoBackupConfig._();

  /// How long a device may go without copying a photo, or without saying
  /// what its library holds, before the page stops trusting what it knows and
  /// warns instead.
  static const Duration staleAfter = Duration(days: 30);

  /// The most paths one report of copied photos may carry, the Quark's limit.
  static const int maxPathsPerReport = 1000;
}
