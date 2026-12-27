import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';

/// The reload button stops working for the rest of the session if one refresh
/// never returns: the in-flight guard is only released after `await refresh()`,
/// and the fetch underneath it has no timeout. That is reachable whenever the
/// connection pool is saturated — a large folder upload does it easily.
///
/// These run under [WidgetTester.runAsync] against real time, because the
/// mixin's own debounce reads DateTime.now(), which pump's fake clock does not
/// move. Hence the small but real durations.
void main() {
  testWidgets('a refresh that never returns does not wedge the next one', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _RefreshProbe()));
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));

    // The initial refresh hangs, as a listing request queued behind an upload
    // would.
    expect(state.starts, 1);

    // Not awaited past the call itself: refresh() bumps `starts` synchronously,
    // and awaiting a refresh that never returns is the whole point.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1200)),
    );
    state.manualRefresh();
    expect(state.starts, 1, reason: 'still genuinely in flight');

    // Past refreshTimeout the guard stops holding the door shut, even though
    // the first fetch never finished, and the reload button works again.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1200)),
    );
    state.manualRefresh();
    expect(state.starts, 2, reason: 'reload works again');

    state.releaseAll();
    await tester.pumpAndSettle();
  });

  testWidgets('a refresh that throws does not wedge the next one', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: _RefreshProbe(throwOnRefresh: true)),
    );
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));

    expect(state.starts, 1);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1200)),
    );
    state.manualRefresh();

    expect(state.starts, 2);
  });

  // #2445: an upload finishing while a periodic refresh is in flight called
  // manualRefresh, which the in-flight guard dropped. The listing that was in
  // flight predated the upload, so the new file never showed.
  testWidgets('a manual refresh blocked by one in flight runs after it', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _RefreshProbe()));
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));
    expect(state.starts, 1);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1200)),
    );
    // A batch of blocked calls owes one refresh, not one each.
    state.manualRefresh();
    state.manualRefresh();
    state.manualRefresh();
    expect(state.starts, 1, reason: 'still in flight');

    await tester.runAsync(() async {
      state.releaseAll();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(state.starts, 2, reason: 'the owed refresh ran once');

    state.releaseAll();
    await tester.pumpAndSettle();
  });

  // #1914: signing in to an account with its own interval reaches pages that
  // are already open.
  testWidgets('the timer restarts when the interval setting changes', (
    tester,
  ) async {
    final interval = AppSettings.instance.refreshInterval;
    final prior = interval.value;
    addTearDown(() => interval.value = prior);
    interval.value = 0;
    await tester.pumpWidget(
      const MaterialApp(
        home: _RefreshProbe(completeImmediately: true, followSettings: true),
      ),
    );
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));
    expect(state.starts, 1);

    // Real timers, for the debounce reads DateTime.now().
    await tester.runAsync(() async {
      interval.value = 1;
      await Future<void>.delayed(const Duration(milliseconds: 1300));
    });
    expect(state.starts, 2, reason: 'the new interval started a timer');

    await tester.runAsync(() async {
      interval.value = 0;
      await Future<void>.delayed(const Duration(milliseconds: 1300));
    });
    expect(state.starts, 2, reason: 'disabling it stopped the timer');
  });

  testWidgets('a manual refresh inside the debounce runs when it lapses', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: _RefreshProbe(completeImmediately: true)),
    );
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(state.starts, 1);

    // The first refresh has finished, but started under a second ago. Called
    // under runAsync so the timer that waits out the debounce is a real one.
    await tester.runAsync(() async {
      state.manualRefresh();
      expect(state.starts, 1, reason: 'debounced');
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    });
    expect(state.starts, 2, reason: 'ran once the debounce lapsed');
  });

  // #3882: a return to the app refreshed every page at once, while the
  // remote-access node was still being checked or restarted, so each one
  // failed with "You're not connected". The resume refresh now waits for the
  // connection check that follows the return.
  testWidgets('a resume refresh waits for the connection to settle', (
    tester,
  ) async {
    final settled = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: _RefreshProbe(
          completeImmediately: true,
          connectionSettled: () => settled.future,
        ),
      ),
    );
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));
    expect(state.starts, 1);
    // Past the debounce, so only the wait can hold the resume refresh back.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );

    await tester.runAsync(() async {
      state.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    expect(state.starts, 1, reason: 'the connection is still settling');

    await tester.runAsync(() async {
      settled.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    expect(state.starts, 2, reason: 'refreshed once it settled');
  });

  // #5728: a page under an open file used to be rebuilt when the file closed.
  // Now it stays, so it has to catch up by itself, and rest meanwhile.
  testWidgets('a page rests under another one and refreshes when it is back', (
    tester,
  ) async {
    final interval = AppSettings.instance.refreshInterval;
    final prior = interval.value;
    addTearDown(() => interval.value = prior);
    interval.value = 1;
    await tester.pumpWidget(
      const MaterialApp(
        home: _RefreshProbe(completeImmediately: true, followSettings: true),
      ),
    );
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));
    final navigator = Navigator.of(state.context);

    navigator.push(MaterialPageRoute<void>(builder: (_) => const Text('file')));
    await tester.pumpAndSettle();
    expect(state.isCovered, isTrue);
    expect(state.coverChanges, [true]);
    final before = state.starts;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1300)),
    );
    await tester.pump(const Duration(seconds: 3));
    expect(state.starts, before, reason: 'the timer rests');

    navigator.pop();
    await tester.pumpAndSettle();
    expect(state.isCovered, isFalse);
    expect(state.coverChanges, [true, false]);
    expect(state.starts, before + 1);

    // A place saved while the file was closing shows too.
    interval.value = 0;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.pump(const Duration(milliseconds: 1100));
    expect(state.starts, before + 2);
  });

  // Photos hears from its viewer whether a photo changed: reloading the library
  // after each one looked at is a lot to ask of a Quark.
  testWidgets('a page that opts out only runs a refresh it missed', (
    tester,
  ) async {
    final interval = AppSettings.instance.refreshInterval;
    final prior = interval.value;
    addTearDown(() => interval.value = prior);
    interval.value = 60;
    await tester.pumpWidget(
      const MaterialApp(
        home: _RefreshProbe(
          completeImmediately: true,
          followSettings: true,
          refreshesWhenUncovered: false,
        ),
      ),
    );
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));
    final navigator = Navigator.of(state.context);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );

    Future<void> openFor(Duration time) async {
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const Text('photo')),
      );
      await tester.pumpAndSettle();
      await tester.pump(time);
      navigator.pop();
      await tester.pumpAndSettle();
    }

    await openFor(const Duration(seconds: 5));
    expect(state.starts, 1);
    await openFor(const Duration(seconds: 60));
    expect(state.starts, 2);
  });

  testWidgets('a dialog neither covers a page nor refreshes it', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: _RefreshProbe(completeImmediately: true)),
    );
    final state = tester.state<_RefreshProbeState>(find.byType(_RefreshProbe));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    showDialog<void>(context: state.context, builder: (_) => const Text('?'));
    await tester.pumpAndSettle();
    expect(state.isCovered, isFalse);
    Navigator.of(state.context).pop();
    await tester.pumpAndSettle();
    expect(state.starts, 1);
  });
}

class _RefreshProbe extends StatefulWidget {
  const _RefreshProbe({
    this.throwOnRefresh = false,
    this.completeImmediately = false,
    this.followSettings = false,
    this.refreshesWhenUncovered = true,
    this.connectionSettled,
  });

  final bool throwOnRefresh;
  final bool completeImmediately;

  /// Uses the interval from settings rather than none.
  final bool followSettings;

  /// Whether the page refreshes when the one over it closes.
  final bool refreshesWhenUncovered;

  /// Stands in for the app's connection check after a resume.
  final Future<void> Function()? connectionSettled;

  @override
  State<_RefreshProbe> createState() => _RefreshProbeState();
}

class _RefreshProbeState extends State<_RefreshProbe>
    with WidgetsBindingObserver, AutoRefreshMixin<_RefreshProbe> {
  int starts = 0;
  final List<bool> coverChanges = [];

  @override
  bool get refreshesWhenUncovered => widget.refreshesWhenUncovered;

  @override
  void didChangeCovered() => coverChanges.add(isCovered);

  final List<Completer<void>> _pending = [];

  // No periodic timer unless asked: most of these are about the in-flight
  // guard, not the schedule.
  @override
  Duration? get refreshInterval =>
      widget.followSettings ? super.refreshInterval : null;

  @override
  Duration get refreshTimeout => const Duration(seconds: 2);

  @override
  Future<void> whenConnectionSettled() =>
      widget.connectionSettled?.call() ?? Future<void>.value();

  @override
  Future<void> refresh() {
    starts++;
    if (widget.throwOnRefresh) {
      return Future<void>.error(Exception('listing failed'));
    }
    if (widget.completeImmediately) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _pending.add(completer);
    return completer.future;
  }

  void releaseAll() {
    for (final completer in _pending) {
      if (!completer.isCompleted) completer.complete();
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
