import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// The remote access panel (#2857): every state, who may change it, its
  /// callbacks, and its keys.
  group('RemoteAccessPanel', () {
    Future<void> pump(
      WidgetTester tester,
      Widget panel, {
      Size size = wideViewport,
    }) => pumpAt(tester, SingleChildScrollView(child: panel), size: size);

    testWidgets('shows a loader while loading', (tester) async {
      await pump(
        tester,
        const RemoteAccessPanel(
          state: RemoteAccessState.off,
          isAdmin: true,
          isLoading: true,
        ),
      );
      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.byKey(const ValueKey('remote_access_set_up')), findsNothing);
    });

    testWidgets('shows the error with Retry', (tester) async {
      var retries = 0;
      await pump(
        tester,
        RemoteAccessPanel(
          state: RemoteAccessState.off,
          isAdmin: true,
          error: "Couldn't load remote access.",
          onRetry: () => retries++,
        ),
      );
      expect(find.text("Couldn't load remote access."), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remote_access_retry')));
      expect(retries, 1);
    });

    testBothViewports('offers an admin setup while off', (tester, size) async {
      var setUps = 0;
      await pump(
        tester,
        RemoteAccessPanel(
          state: RemoteAccessState.off,
          isAdmin: true,
          onSetUp: () => setUps++,
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Reach your Quark from anywhere'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote_access_status_off')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('remote_access_set_up')));
      expect(setUps, 1);
      expect(
        find.byKey(const ValueKey('remote_access_member_note')),
        findsNothing,
      );
    });

    testWidgets('tells a member who can turn it on', (tester) async {
      await pump(
        tester,
        const RemoteAccessPanel(state: RemoteAccessState.off, isAdmin: false),
      );
      expect(
        find.byKey(const ValueKey('remote_access_member_note')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('remote_access_set_up')), findsNothing);
      // The panel is already on Settings, Network: sending the reader there
      // again reads like a wrong turn (#2901).
      final note = tester.widget<Text>(
        find.byKey(const ValueKey('remote_access_member_note')),
      );
      expect(note.data, isNot(contains('Settings')));
      expect(note.data, isNot(contains('Network')));
      expect(note.data, contains('Ask an admin'));
    });

    testWidgets('turning the switch off asks to turn off', (tester) async {
      var turnOffs = 0;
      await pump(
        tester,
        RemoteAccessPanel(
          state: RemoteAccessState.on,
          isAdmin: true,
          onTurnOff: () => turnOffs++,
        ),
      );
      expect(
        find.byKey(const ValueKey('remote_access_status_on')),
        findsOneWidget,
      );
      expect(find.text('Reachable away from home'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remote_access_switch')));
      expect(turnOffs, 1);
    });

    testWidgets('gives a member a switch they cannot move', (tester) async {
      await pump(
        tester,
        const RemoteAccessPanel(state: RemoteAccessState.on, isAdmin: false),
      );
      final toggle = tester.widget<Switch>(
        find.byKey(const ValueKey('remote_access_switch')),
      );
      expect(toggle.value, isTrue);
      expect(toggle.onChanged, isNull);
    });

    testWidgets('shows connecting with a loader', (tester) async {
      await pump(
        tester,
        const RemoteAccessPanel(
          state: RemoteAccessState.connecting,
          isAdmin: true,
        ),
      );
      expect(
        find.byKey(const ValueKey('remote_access_status_connecting')),
        findsOneWidget,
      );
      expect(find.text('Connecting…'), findsOneWidget);
      expect(find.byType(QuarkLoader), findsOneWidget);
    });

    testBothViewports('a failure shows its steps, Try again and Turn off', (
      tester,
      size,
    ) async {
      final taps = <String>[];
      await pump(
        tester,
        RemoteAccessPanel(
          state: RemoteAccessState.failing,
          isAdmin: true,
          failure: 'It could not connect.',
          failureSteps: const ['First thing.', 'Second thing.'],
          onTryAgain: () => taps.add('again'),
          onTurnOff: () => taps.add('off'),
          onGetHelp: () => taps.add('help'),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.text("Couldn't connect"), findsOneWidget);
      expect(find.text('It could not connect.'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('Second thing.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remote_access_try_again')));
      await tester.tap(find.byKey(const ValueKey('remote_access_turn_off')));
      await tester.tap(find.byKey(const ValueKey('remote_access_get_help')));
      expect(taps, ['again', 'off', 'help']);
    });

    testWidgets('a failure offers a member no buttons', (tester) async {
      await pump(
        tester,
        const RemoteAccessPanel(
          state: RemoteAccessState.failing,
          isAdmin: false,
          failure: 'It could not connect.',
        ),
      );
      expect(
        find.byKey(const ValueKey('remote_access_try_again')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote_access_turn_off')),
        findsNothing,
      );
    });

    testWidgets('disables every control while working', (tester) async {
      await pump(
        tester,
        const RemoteAccessPanel(
          state: RemoteAccessState.failing,
          isAdmin: true,
          isWorking: true,
          failure: 'It could not connect.',
        ),
      );
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('remote_access_switch')))
            .onChanged,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('remote_access_turn_off')),
            )
            .onPressed,
        isNull,
      );
    });

    testLargeText('survives large text while failing', (tester, size) async {
      await pump(
        tester,
        const RemoteAccessPanel(
          state: RemoteAccessState.failing,
          isAdmin: true,
          failure: 'It could not connect.',
          failureSteps: ['Make sure your home internet is working.'],
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
    });

    // #4543: the support ID shows on or off, and copies the household.
    for (final state in [RemoteAccessState.off, RemoteAccessState.on]) {
      testBothViewports('shows the support ID while ${state.name}', (
        tester,
        size,
      ) async {
        final copied = <String>[];
        await pump(
          tester,
          RemoteAccessPanel(
            state: state,
            isAdmin: false,
            household: 'household-0123456789abcdef',
            nodeName: 'quark-abcd1234',
            onCopySupportId: (text) async => copied.add(text),
          ),
          size: size,
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Support ID'), findsOneWidget);
        expect(find.text('household-0123456789abcdef'), findsOneWidget);
        expect(find.text('quark-abcd1234'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('copy_button')));
        expect(copied, ['household-0123456789abcdef']);
      });
    }

    testWidgets('leaves the support ID out before enrollment', (tester) async {
      await pump(
        tester,
        RemoteAccessPanel(
          state: RemoteAccessState.off,
          isAdmin: true,
          onCopySupportId: (_) async {},
        ),
      );
      expect(
        find.byKey(const ValueKey('remote_access_support_id')),
        findsNothing,
      );
    });

    testBothViewports('shows unavailableReason in place of controls', (
      tester,
      size,
    ) async {
      await pump(
        tester,
        const RemoteAccessPanel(
          state: RemoteAccessState.off,
          isAdmin: true,
          unavailableReason:
              'Remote access is unavailable in multi-instance mode.',
          household: 'household-0123456789abcdef',
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('remote_access_unavailable')),
        findsOneWidget,
      );
      expect(
        find.text('Remote access is unavailable in multi-instance mode.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('remote_access_set_up')), findsNothing);
      expect(find.byKey(const ValueKey('remote_access_switch')), findsNothing);
      expect(
        find.byKey(const ValueKey('remote_access_support_id')),
        findsNothing,
      );
    });
  });

  /// The remote access setup sheet's content (#2857): the intro, the
  /// checklist at each stage, and the done screen.
  group('RemoteAccessSetupView', () {
    Semantics stepSemantics(WidgetTester tester, int n) =>
        tester.widget<Semantics>(
          find
              .descendant(
                of: find.byKey(ValueKey('remote_access_setup_step_$n')),
                matching: find.byType(Semantics),
              )
              .first,
        );

    testBothViewports('the intro turns on, or leaves', (tester, size) async {
      final taps = <String>[];
      await pumpInSheet(
        tester,
        RemoteAccessSetupView(
          stage: RemoteAccessSetupStage.intro,
          onTurnOn: () => taps.add('on'),
          onNotNow: () => taps.add('later'),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Turn on remote access'), findsWidgets);
      expect(
        find.textContaining('Encrypted; everyone still signs in'),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote_access_setup_turn_on')),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_setup_turn_on')),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote_access_setup_not_now')),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_setup_not_now')),
      );
      expect(taps, ['on', 'later']);
    });

    testWidgets('never names the networking underneath', (tester) async {
      for (final stage in RemoteAccessSetupStage.values) {
        await pumpInSheet(tester, RemoteAccessSetupView(stage: stage));
        expect(find.textContaining('Tailscale'), findsNothing);
        expect(find.textContaining('tailnet'), findsNothing);
      }
    });

    for (final (description, stage, first, second) in [
      (
        'preparing works on the first step',
        RemoteAccessSetupStage.preparing,
        'in progress',
        'waiting',
      ),
      (
        'connecting has finished the first step',
        RemoteAccessSetupStage.connecting,
        'done',
        'in progress',
      ),
    ]) {
      testWidgets(description, (tester) async {
        await pumpInSheet(tester, RemoteAccessSetupView(stage: stage));
        expect(find.text('Setting up remote access'), findsOneWidget);
        expect(
          stepSemantics(tester, 1).properties.label,
          'Preparing a private connection, $first',
        );
        expect(
          stepSemantics(tester, 2).properties.label,
          'Connecting your Quark, $second',
        );
        // Nothing the Quark reports marks a check after it joins, so there is
        // no third step to sit idle beside a spinner (#2903).
        expect(
          find.byKey(const ValueKey('remote_access_setup_step_3')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('remote_access_setup_done')),
          findsNothing,
        );
      });
    }

    testBothViewports('done ticks every step and closes', (tester, size) async {
      var closes = 0;
      await pumpInSheet(
        tester,
        RemoteAccessSetupView(
          stage: RemoteAccessSetupStage.done,
          onDone: () => closes++,
        ),
        size: size,
      );
      expect(find.text('Remote access is on'), findsOneWidget);
      expect(find.byType(QuarkLoader), findsNothing);
      for (final (step, label) in [
        (1, 'Preparing a private connection'),
        (2, 'Connecting your Quark'),
      ]) {
        expect(stepSemantics(tester, step).properties.label, '$label, done');
      }
      expect(
        find.byKey(const ValueKey('remote_access_setup_step_3')),
        findsNothing,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote_access_setup_done')),
      );
      await tester.tap(find.byKey(const ValueKey('remote_access_setup_done')));
      expect(closes, 1);
    });

    testLargeText('the intro survives large text', (tester, size) async {
      await pumpInSheet(
        tester,
        const RemoteAccessSetupView(stage: RemoteAccessSetupStage.intro),
        size: size,
      );
      expect(tester.takeException(), isNull);
    });
  });

  /// The confirmation before an admin turns remote access off for everyone
  /// (#2857).
  group('RemoteAccessTurnOffDialog', () {
    testBothViewports('says what turning off does, and asks', (
      tester,
      size,
    ) async {
      final taps = <String>[];
      await pumpAt(
        tester,
        RemoteAccessTurnOffDialog(
          onCancel: () => taps.add('cancel'),
          onConfirm: () => taps.add('confirm'),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Turn off remote access for everyone?'), findsOneWidget);
      expect(find.textContaining('Home Wi-Fi keeps working'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('remote_access_turn_off_cancel')),
      );
      await tester.tap(
        find.byKey(const ValueKey('remote_access_turn_off_confirm')),
      );
      expect(taps, ['cancel', 'confirm']);
    });

    testLargeText('survives large text', (tester, size) async {
      await pumpAt(
        tester,
        RemoteAccessTurnOffDialog(onCancel: () {}, onConfirm: () {}),
        size: size,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
