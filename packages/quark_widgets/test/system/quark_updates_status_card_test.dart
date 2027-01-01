import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/core/quark_loader/quark_loader_painter.dart';

import '../support/pump.dart';

/// Covers [QuarkUpdatesStatusCard]: every visual state, both viewports, large
/// text, dark and light tokens, reduced motion, callbacks, and documented keys.
void main() {
  QuarkUpdatesStatusCard readyCard({
    VoidCallback? onCheckNow,
    VoidCallback? onDefer,
    VoidCallback? onOpenInstalledReleaseNotes,
    VoidCallback? onOpenAvailableReleaseNotes,
    bool canCheckNow = true,
    bool canDefer = false,
    bool isCheckingNow = false,
    bool isDeferring = false,
    String? error,
    String? rollbackNote,
  }) => QuarkUpdatesStatusCard(
    state: QuarkUpdateState.updateReady,
    headline: 'Update ready',
    message:
        'Version v0.43.0 is ready and will finish installing when '
        'the device restarts.',
    installedVersion: 'v0.42.0',
    availableVersion: 'v0.43.0',
    rollbackNote: rollbackNote,
    lastCheckedLabel: 'Last checked: Dec 18, 2026 at 3:00 AM',
    nextRetryLabel: 'Next automatic try: Dec 19, 2026 at 3:00 AM',
    canCheckNow: canCheckNow,
    canDefer: canDefer,
    isCheckingNow: isCheckingNow,
    isDeferring: isDeferring,
    error: error,
    onCheckNow: onCheckNow,
    onDefer: onDefer,
    onOpenInstalledReleaseNotes: onOpenInstalledReleaseNotes,
    onOpenAvailableReleaseNotes: onOpenAvailableReleaseNotes,
  );

  testWidgets('shows a loader while initial loading is in progress', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkUpdatesStatusCard(
        state: QuarkUpdateState.idle,
        headline: 'Checking status',
        message: '',
        installedVersion: 'v0.42.0',
        isLoading: true,
      ),
    );
    expect(find.byKey(const ValueKey('updates_status_card')), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      find.byKey(const ValueKey('updates_installed_version')),
      findsNothing,
    );
  });

  testWidgets('renders every documented key and version detail', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: readyCard(
          canDefer: true,
          rollbackNote: 'The previous update was skipped automatically.',
          error: "Couldn't check for updates.",
          onCheckNow: () {},
          onDefer: () {},
          onOpenInstalledReleaseNotes: () {},
          onOpenAvailableReleaseNotes: () {},
        ),
      ),
    );

    expect(find.byKey(const ValueKey('updates_status_card')), findsOneWidget);
    expect(find.byKey(const ValueKey('updates_status_badge')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('updates_status_message')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('updates_rollback_note')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('updates_installed_version')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('updates_available_version')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('updates_release_notes_button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('updates_available_notes_button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('updates_last_checked')), findsOneWidget);
    expect(find.byKey(const ValueKey('updates_next_retry')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('updates_check_now_button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('updates_defer_button')), findsOneWidget);
    expect(find.byKey(const ValueKey('updates_status_error')), findsOneWidget);
    expect(find.text('v0.42.0'), findsOneWidget);
    expect(find.text('v0.43.0'), findsOneWidget);
    expect(find.text("Couldn't check for updates."), findsOneWidget);
  });

  testWidgets('hides action buttons when updates are unavailable', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkUpdatesStatusCard(
        state: QuarkUpdateState.unavailable,
        headline: 'Managed outside Quark',
        message: "Automatic updates aren't available on this device.",
        installedVersion: 'v0.42.0',
      ),
    );
    expect(
      find.byKey(const ValueKey('updates_check_now_button')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('updates_defer_button')), findsNothing);
    expect(find.text('Managed outside Quark'), findsOneWidget);
  });

  testWidgets('fires every callback once and disables controls when inactive', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: readyCard(
          canCheckNow: true,
          canDefer: true,
          onCheckNow: () => events.add('check'),
          onDefer: () => events.add('defer'),
          onOpenInstalledReleaseNotes: () => events.add('installedNotes'),
          onOpenAvailableReleaseNotes: () => events.add('availableNotes'),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('updates_release_notes_button')),
    );
    await tester.tap(
      find.byKey(const ValueKey('updates_available_notes_button')),
    );
    await tester.tap(find.byKey(const ValueKey('updates_check_now_button')));
    await tester.tap(find.byKey(const ValueKey('updates_defer_button')));
    await tester.pump();

    expect(events, ['installedNotes', 'availableNotes', 'check', 'defer']);

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: readyCard(
          canCheckNow: false,
          canDefer: true,
          isDeferring: true,
          onCheckNow: () => events.add('shouldNotFire'),
          onDefer: () => events.add('shouldNotFire'),
        ),
      ),
    );
    final checkBtn = tester.widget<FilledButton>(
      find.byKey(const ValueKey('updates_check_now_button')),
    );
    final deferBtn = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('updates_defer_button')),
    );
    expect(checkBtn.onPressed, isNull);
    expect(deferBtn.onPressed, isNull);
  });

  testWidgets('offers a device restart only when the caller says so', (
    tester,
  ) async {
    const key = ValueKey('updates_restart_device_button');
    var restarts = 0;
    QuarkUpdatesStatusCard card({required bool canRestartDevice}) =>
        QuarkUpdatesStatusCard(
          state: QuarkUpdateState.updateReady,
          headline: 'Update ready',
          message: '',
          installedVersion: 'v0.42.0',
          availableVersion: 'v0.43.0',
          canRestartDevice: canRestartDevice,
          onRestartDevice: () => restarts++,
        );

    await pumpAt(tester, card(canRestartDevice: false));
    expect(find.byKey(key), findsNothing);

    await pumpAt(tester, card(canRestartDevice: true));
    expect(find.widgetWithText(FilledButton, 'Restart'), findsOneWidget);
    await tester.tap(find.byKey(key));
    expect(restarts, 1);
  });

  for (final state in QuarkUpdateState.values) {
    testBothViewports(
      'renders ${state.name} as a plain status line without background or border',
      (tester, size) async {
        await pumpAt(
          tester,
          SingleChildScrollView(
            child: QuarkUpdatesStatusCard(
              state: state,
              headline: 'Status ${state.name}',
              message: 'Plain-language status description for ${state.name}.',
              installedVersion: 'v0.42.0',
              availableVersion: state == QuarkUpdateState.updateReady
                  ? 'v0.43.0'
                  : null,
              canCheckNow: state != QuarkUpdateState.installing,
              canRestartDevice: state == QuarkUpdateState.updateReady,
              onRestartDevice: () {},
              canDefer:
                  state == QuarkUpdateState.installing ||
                  state == QuarkUpdateState.deferred,
              onCheckNow: () {},
              onDefer: () {},
            ),
          ),
          size: size,
        );

        final badge = find.byKey(const ValueKey('updates_status_badge'));
        expect(badge, findsOneWidget);
        for (final type in [
          DecoratedBox,
          ColoredBox,
          Container,
          Material,
          Padding,
        ]) {
          expect(
            find.descendant(
              of: badge,
              matching: find.byType(type),
              matchRoot: true,
            ),
            findsNothing,
          );
        }

        const tokens = QuarkTokens.dark;
        if (state == QuarkUpdateState.installing) {
          expect(
            find.descendant(of: badge, matching: find.byType(QuarkLoader)),
            findsOneWidget,
          );
          expect(
            find.descendant(of: badge, matching: find.byType(Icon)),
            findsNothing,
          );
        } else {
          expect(
            find.descendant(of: badge, matching: find.byType(QuarkLoader)),
            findsNothing,
          );
          final icon = tester.widget<Icon>(
            find.descendant(of: badge, matching: find.byType(Icon)),
          );
          final expectedColor = switch (state) {
            QuarkUpdateState.upToDate => tokens.success,
            QuarkUpdateState.updateReady ||
            QuarkUpdateState.installing => tokens.primary,
            QuarkUpdateState.deferred ||
            QuarkUpdateState.rolledBack => tokens.warning,
            QuarkUpdateState.failed => tokens.error,
            QuarkUpdateState.idle ||
            QuarkUpdateState.unavailable => tokens.secondaryForeground,
          };
          expect(icon.color, expectedColor);
        }

        expect(tester.takeException(), isNull);
      },
    );
  }

  testBothViewports('honors reduced motion while installing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: SingleChildScrollView(
          child: QuarkUpdatesStatusCard(
            state: QuarkUpdateState.installing,
            headline: 'Installing update',
            message: 'Checking for updates...',
            installedVersion: 'v0.42.0',
          ),
        ),
      ),
      size: size,
    );

    final switcher = tester.widget<AnimatedSwitcher>(
      find.byType(AnimatedSwitcher),
    );
    expect(switcher.duration, Duration.zero);

    final painter =
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: find.byType(QuarkLoader),
                    matching: find.byType(CustomPaint),
                  ),
                )
                .painter!
            as QuarkLoaderPainter;
    expect(painter.progress, isNull);
    expect(tester.takeException(), isNull);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets(
      '$label: status icon, headline, and error colors come from tokens',
      (tester) async {
        await pumpAt(
          tester,
          const SingleChildScrollView(
            child: QuarkUpdatesStatusCard(
              state: QuarkUpdateState.upToDate,
              headline: 'Up to date',
              message: 'Quark is up to date.',
              installedVersion: 'v0.42.0',
              error: "Couldn't check for updates.",
            ),
          ),
          brightness: brightness,
        );

        final badge = find.byKey(const ValueKey('updates_status_badge'));
        expect(
          find.descendant(
            of: badge,
            matching: find.byType(DecoratedBox),
            matchRoot: true,
          ),
          findsNothing,
        );
        final icon = tester.widget<Icon>(
          find.descendant(of: badge, matching: find.byType(Icon)),
        );
        expect(icon.color, tokens.success);
        final headline = tester.widget<Text>(
          find.descendant(of: badge, matching: find.text('Up to date')),
        );
        expect(headline.style?.color, tokens.cardForeground);
        final errorText = tester.widget<Text>(
          find.byKey(const ValueKey('updates_status_error')),
        );
        expect(errorText.style?.color, tokens.error);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testBothViewports('survives long copy without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkUpdatesStatusCard(
          state: QuarkUpdateState.rolledBack,
          headline: 'Returned to previous version because startup timed out',
          message:
              'The last update did not start properly, so Quark returned to '
                  'the previous working version and kept all household files safe. ' *
              3,
          installedVersion: 'v0.42.0-rc.12345678',
          availableVersion: 'v0.43.0-rc.87654321',
          lastCheckedLabel: 'Last checked: December 18, 2026 at 11:59 PM',
          canCheckNow: true,
          canDefer: true,
          onCheckNow: () {},
          onDefer: () {},
          onOpenInstalledReleaseNotes: () {},
          onOpenAvailableReleaseNotes: () {},
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  testLargeText('lays out cleanly', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: readyCard(
          canCheckNow: true,
          canDefer: true,
          onCheckNow: () {},
          onDefer: () {},
          onOpenInstalledReleaseNotes: () {},
          onOpenAvailableReleaseNotes: () {},
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });
}
