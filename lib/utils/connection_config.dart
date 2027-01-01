/// Timings for choosing between a Quark's home and remote-access address
/// (#1880), read by `ConnectionController`.
abstract final class ConnectionConfig {
  /// How long the home address gets to answer before the app tries the
  /// remote one. Short: on the home network a Quark answers in milliseconds,
  /// and every second here is a second the app looks stuck away from home.
  static const Duration lanProbeTimeout = Duration(seconds: 2);

  /// How long the remote-access address gets to answer. Longer than the LAN
  /// probe, since it crosses the internet and a relay.
  static const Duration remoteProbeTimeout = Duration(seconds: 5);

  /// How often the app checks again while it has a working address.
  ///
  /// On the remote address this is how soon it moves back to the home one
  /// after the phone rejoins the home network. On the home address it is how
  /// soon it notices having left, and it also re-reads the Quark's
  /// remote-access address so a change in Settings reaches this list.
  static const Duration recheckInterval = Duration(seconds: 30);

  /// The first wait before trying again after neither address answered.
  static const Duration offlineBackoffInitial = Duration(seconds: 2);

  /// The longest wait between tries while offline. The backoff doubles from
  /// [offlineBackoffInitial] up to this.
  static const Duration offlineBackoffMax = Duration(minutes: 1);

  /// The least time between two checks started because the remote-access
  /// proxy said the Quark did not answer over the tunnel (#3884). A screen of
  /// thumbnails fails together, and each check restarts the last one, so
  /// without a gap a dead path would be probed over and over and never settle.
  static const Duration unavailableRecheckGap = Duration(seconds: 10);

  /// The longest a page's refresh on a return to the app waits for the
  /// connection check that follows it (#3882). A node that has to restart
  /// can take far longer to rejoin; past this the page refreshes anyway and
  /// shows "Reconnecting…" if the Quark is not there yet.
  static const Duration resumeSettleTimeout = Duration(seconds: 15);

  /// How many checks in a row the connection service has to stay silent
  /// before the app says so (#5660). One silent check is a phone changing
  /// networks more often than a service that is gone.
  static const int serviceUnreachableChecks = 3;

  /// How many times a background run asks the Quark for an answer over a
  /// remote-access connection it has just started (#5566). The first request
  /// through a fresh one can time out while the two devices find each other,
  /// and the next run may be an hour away.
  static const int runRemoteProbeAttempts = 3;

  /// How long a short background wake gives an in-flight request to wrap up
  /// after the OS reclaims execution time.
  static const Duration backgroundStopGrace = Duration(seconds: 2);

  /// How long a background wake waits for its remote-access tunnel to close
  /// before answering the OS. Kept within Android's 5 s worker stop grace.
  static const Duration backgroundDisconnectTimeout = Duration(seconds: 4);
}
