import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Compact on-screen controls for hands-free auto-advance (#4915): renders
/// speed, slower/faster, pause/resume, and stop controls at narrow and wide
/// viewports, honors disabled bounds, uses theme tokens, and clears tap-target
/// and text-scale checks.
void main() {
  Widget bar({
    int wordsPerMinute = 250,
    bool isPaused = false,
    VoidCallback? onSlower,
    VoidCallback? onFaster,
    VoidCallback? onTogglePause,
    VoidCallback? onStop,
  }) => Center(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: QuarkBookAutoAdvanceBar(
        wordsPerMinute: wordsPerMinute,
        isPaused: isPaused,
        onSlower: onSlower,
        onFaster: onFaster,
        onTogglePause: onTogglePause ?? () {},
        onStop: onStop ?? () {},
      ),
    ),
  );

  testBothViewports('lays out without overflow in running and paused states', (
    tester,
    size,
  ) async {
    for (final paused in [false, true]) {
      await pumpAt(
        tester,
        bar(isPaused: paused, onSlower: () {}, onFaster: () {}),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('book_auto_advance_bar')),
        findsOneWidget,
      );
      expect(find.text('250 wpm'), findsOneWidget);
      expect(
        find.byIcon(paused ? QuarkIcons.play_arrow : QuarkIcons.pause),
        findsOneWidget,
      );
    }
  });

  testWidgets('fires every callback once in order and emits documented keys', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      bar(
        onSlower: () => events.add('slower'),
        onFaster: () => events.add('faster'),
        onTogglePause: () => events.add('togglePause'),
        onStop: () => events.add('stop'),
      ),
    );

    expect(
      find.byKey(const ValueKey('book_auto_advance_speed')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('book_auto_advance_slower')));
    await tester.tap(find.byKey(const ValueKey('book_auto_advance_faster')));
    await tester.tap(
      find.byKey(const ValueKey('book_auto_advance_pause_resume')),
    );
    await tester.tap(find.byKey(const ValueKey('book_auto_advance_stop')));
    await tester.pump();

    expect(events, ['slower', 'faster', 'togglePause', 'stop']);
  });

  testWidgets('disables slower and faster buttons when callbacks are null', (
    tester,
  ) async {
    await pumpAt(tester, bar(onSlower: null, onFaster: null));
    final slower = tester.widget<IconButton>(
      find.byKey(const ValueKey('book_auto_advance_slower')),
    );
    final faster = tester.widget<IconButton>(
      find.byKey(const ValueKey('book_auto_advance_faster')),
    );
    expect(slower.onPressed, isNull);
    expect(faster.onPressed, isNull);
  });

  testWidgets('every icon button carries a tooltip', (tester) async {
    for (final paused in [false, true]) {
      await pumpAt(
        tester,
        bar(isPaused: paused, onSlower: () {}, onFaster: () {}),
      );
      for (final button in tester.widgetList<IconButton>(
        find.byType(IconButton),
      )) {
        expect(button.tooltip, isNotNull);
      }
      final toggle = tester.widget<IconButton>(
        find.byKey(const ValueKey('book_auto_advance_pause_resume')),
      );
      expect(toggle.tooltip, paused ? 'Resume' : 'Pause');
    }
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from tokens', (tester) async {
      await pumpAt(
        tester,
        bar(onSlower: () {}, onFaster: () {}),
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      final material = tester.widget<Material>(
        find.byKey(const ValueKey('book_auto_advance_bar')),
      );
      expect(material.color, tokens.card);
      final speed = tester.widget<Text>(
        find.byKey(const ValueKey('book_auto_advance_speed')),
      );
      expect(speed.style?.color, tokens.foreground);

      await pumpAt(
        tester,
        bar(isPaused: true, onSlower: () {}, onFaster: () {}),
        brightness: brightness,
      );
      final pausedSpeed = tester.widget<Text>(
        find.byKey(const ValueKey('book_auto_advance_speed')),
      );
      expect(pausedSpeed.style?.color, tokens.mutedForeground);
    });
  }

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      bar(onSlower: () {}, onFaster: () {}),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together at large text scales', (tester, size) async {
    await pumpAt(
      tester,
      bar(wordsPerMinute: 800, onSlower: () {}, onFaster: () {}),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
