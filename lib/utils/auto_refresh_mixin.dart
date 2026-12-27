import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/services/app_settings.dart';

/// Adds auto-refresh and non-disruptive loading state to a [State].
///
/// Usage:
/// ```dart
/// class _MyPageState extends State<MyPage>
///     with AutoRefreshMixin {
///
///   @override
///   Duration get refreshInterval => const Duration(seconds: 30);
///
///   @override
///   Future<void> refresh() async {
///     // fetch data; update state inside here
///   }
/// }
/// ```
///
/// A page opened over this one, a file or a drill-down, leaves this State alive
/// underneath. Until it closes the timer does nothing, and then the page
/// refreshes once more, so it shows what changed in there (#5728), unless
/// [refreshesWhenUncovered] says it finds out by itself.
///
/// In the widget tree, use [isInitialLoad] for full-screen spinners and
/// [isRefreshing] for the in-progress indicator on the refresh button.
mixin AutoRefreshMixin<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  /// True only for the very first load (no data yet).
  bool isInitialLoad = true;

  /// True while a refresh (initial or subsequent) is in flight.
  bool isRefreshing = false;

  Timer? _refreshTimer;
  bool _refreshInFlight = false;
  DateTime? _lastRefreshStarted;

  /// A [manualRefresh] was turned away by the guards and still has to run.
  bool _refreshOwed = false;
  Timer? _owedRefreshTimer;

  /// Runs while another page slides over this one or off it.
  Animation<double>? _coverAnimation;
  bool _isCovered = false;

  /// A refresh came due under another page, and waits for it to close.
  bool _refreshMissed = false;

  /// True while another page is over this one, from the moment it starts to
  /// slide in until it is gone. A dialog or a sheet does not count.
  bool get isCovered => _isCovered;

  /// Whether to refresh once the page over this one closes. A page that hears
  /// from what it opens whether anything changed, and refreshes then, says no:
  /// browsing photos would otherwise reload the library after each one. A
  /// refresh that came due meanwhile still runs.
  bool get refreshesWhenUncovered => true;

  /// How often to auto-refresh. Reads from [AppSettings.refreshInterval] by
  /// default, and the timer restarts when that changes, as on signing in to
  /// an account with its own (#1914). Override to use a fixed interval regardless of settings.
  /// Return null or [Duration.zero] to disable auto-refresh.
  Duration? get refreshInterval {
    final seconds = AppSettings.instance.refreshIntervalSeconds;
    return seconds > 0 ? Duration(seconds: seconds) : null;
  }

  /// Perform the data fetch. Called on initial load and on each auto-refresh.
  /// Update your widget state inside this method.
  Future<void> refresh();

  /// How long a refresh may be in flight before another is allowed to start.
  ///
  /// Not a request timeout — the earlier fetch carries on, it just stops
  /// holding the door shut. Without this a single request that never returns
  /// leaves [_refreshInFlight] true and every later refresh, the reload button
  /// included, returns immediately for the rest of the session. A saturated
  /// connection pool reaches that easily, which a large upload creates.
  Duration get refreshTimeout => const Duration(seconds: 30);

  /// Completes once the connection check that follows a return to the app
  /// has settled, so the resume refresh does not race a remote-access node
  /// that is being checked or restarted (#3882). Bounded by the controller.
  /// Tests override it.
  Future<void> whenConnectionSettled() =>
      ConnectionController.instance.whenResumed();

  /// Called right after [isRefreshing] changes, for a parent that shows it
  /// where this State does not build, such as the app bar of the page a tab
  /// sits in. It can run from [initState], mid-build, so an override that
  /// sets another widget's state has to wait for the frame.
  void didChangeRefreshing() {}

  /// Called after the frame in which [isCovered] changed, for a page with more
  /// to stop or restart than its refreshes.
  void didChangeCovered() {}

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppSettings.instance.refreshInterval.addListener(_startTimer);
    _triggerRefresh(initial: true);
    _startTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(animation, _coverAnimation)) return;
    _coverAnimation?.removeStatusListener(_onCoverChanged);
    _coverAnimation = animation?..addStatusListener(_onCoverChanged);
    _isCovered = !(animation?.isDismissed ?? true);
  }

  /// The animation tells of every way a page above can close: a pop, and a
  /// browser's own Back, which completes no `push` future.
  void _onCoverChanged(AnimationStatus status) {
    final covered = !status.isDismissed;
    if (covered == _isCovered) return;
    _isCovered = covered;
    // The navigator can report this mid-build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || covered != _isCovered) return;
      didChangeCovered();
      if (covered) return;
      final missed = _refreshMissed;
      _refreshMissed = false;
      if (!refreshesWhenUncovered) {
        if (missed) unawaited(manualRefresh());
        return;
      }
      // The first shows a rename or a delete at once. A reader or a player
      // saves its place only as it is disposed, which was this frame; the
      // second is owed, so it runs a second later and shows that too.
      unawaited(manualRefresh());
      unawaited(manualRefresh());
    });
  }

  @override
  void dispose() {
    _coverAnimation?.removeStatusListener(_onCoverChanged);
    AppSettings.instance.refreshInterval.removeListener(_startTimer);
    _refreshTimer?.cancel();
    _owedRefreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startTimer();
      unawaited(_refreshAfterResume());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _refreshTimer?.cancel();
    }
  }

  /// Call from a manual refresh button, or after a mutation. Same guard as
  /// the timer, except that a call the guard turns away is not dropped: one
  /// more refresh runs once the one in flight settles and the debounce lapses,
  /// however many calls were turned away in the meantime. A refresh already in
  /// flight may have fetched before the mutation landed (#2445).
  Future<void> manualRefresh() => _triggerRefresh(owe: true);

  Future<void> _refreshAfterResume() async {
    // Every observer hears the resume in the same synchronous pass. Yielding
    // once lets the connection controller's own observer start its check
    // first, whichever was registered first.
    await Future<void>.value();
    await whenConnectionSettled();
    if (mounted) _refreshUnlessCovered();
  }

  void _startTimer() {
    _refreshTimer?.cancel();
    final interval = refreshInterval;
    if (interval == null || interval == Duration.zero) return;
    _refreshTimer = Timer.periodic(interval, (_) => _refreshUnlessCovered());
  }

  void _refreshUnlessCovered() {
    if (_isCovered) {
      _refreshMissed = true;
    } else {
      unawaited(_triggerRefresh());
    }
  }

  Future<void> _triggerRefresh({bool initial = false, bool owe = false}) async {
    final now = DateTime.now();
    final startedAt = _lastRefreshStarted;

    if (_refreshInFlight) {
      // Let one through if the refresh holding the flag has been "in flight"
      // implausibly long. A fetch with no timeout can hang indefinitely — a
      // listing queued behind a large upload will — and without this the flag
      // never clears and refreshing is dead for the rest of the session. The
      // stale one is left to finish or not; whichever resolves last simply
      // clears the flag.
      if (startedAt == null || now.difference(startedAt) < refreshTimeout) {
        if (owe) _refreshOwed = true;
        return;
      }
      debugPrint(
        '[auto_refresh_mixin.dart] previous refresh still in flight after '
        '$refreshTimeout; starting another rather than staying wedged',
      );
    } else if (!initial &&
        startedAt != null &&
        now.difference(startedAt) < const Duration(seconds: 1)) {
      // Debounce: suppress calls that arrive within 1s of a refresh that has
      // already started (e.g. lifecycle resume + timer firing simultaneously).
      // This prevents the duplicate /storage/devices/status calls seen in #1022.
      // An owed call waits out the rest of the window instead.
      if (owe) {
        _owedRefreshTimer ??= Timer(
          const Duration(seconds: 1) - now.difference(startedAt),
          () {
            _owedRefreshTimer = null;
            if (mounted) _triggerRefresh(owe: true);
          },
        );
      }
      return;
    }

    _refreshInFlight = true;
    _refreshOwed = false;
    _lastRefreshStarted = now;
    if (mounted) {
      setState(() => isRefreshing = true);
      didChangeRefreshing();
    }
    try {
      await refresh();
    } catch (e) {
      // A refresh that failed is not a reason to stop refreshing.
      debugPrint('[auto_refresh_mixin.dart] refresh() failed: $e');
    } finally {
      _refreshInFlight = false;
      if (mounted) {
        setState(() {
          isRefreshing = false;
          if (initial) isInitialLoad = false;
        });
        didChangeRefreshing();
        if (_refreshOwed) unawaited(_triggerRefresh(owe: true));
      }
    }
  }
}
