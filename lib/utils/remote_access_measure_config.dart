/// Tuning for the connection check on Settings › This device (#4469).
abstract final class RemoteAccessMeasureConfig {
  /// How much the check downloads to time the connection: the 10 MB the
  /// measurement plan asks for.
  static const int downloadBytes = 10 * 1024 * 1024;

  /// How long the download may run before the check stops it and works out
  /// the speed from what arrived, so a slow connection is not held for
  /// minutes.
  static const Duration downloadLimit = Duration(seconds: 20);

  /// How many tiny requests time the Quark's answer; the quickest counts, so
  /// one that had to open a connection first does not.
  static const int answerTries = 3;

  /// How many pings the device's remote access node sends inside the tunnel.
  static const int pingCount = 5;

  /// How long the check waits for the Quark's own network check (admins
  /// only), which is left out of the results when it takes longer.
  static const Duration quarkNetworkTimeout = Duration(seconds: 12);

  /// An answer quicker than this many milliseconds reads as quick.
  static const double quickAnswerMs = 60;

  /// An answer slower than this many milliseconds reads as slow.
  static const double slowAnswerMs = 150;

  /// Below this many megabits a second photos take a while to open.
  static const double slowMbps = 2;

  /// From this many megabits a second most video plays.
  static const double videoMbps = 10;

  /// From this many megabits a second everything is comfortable.
  static const double fastMbps = 25;
}
