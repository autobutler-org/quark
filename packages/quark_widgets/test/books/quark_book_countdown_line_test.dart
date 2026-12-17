import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Thin countdown progress line for paged auto-advance (#4915): renders cleanly
/// at both viewports, clamps progress to [0, 1], and takes its track and fill
/// colors from [QuarkTokens] in running and paused states.
void main() {
  testBothViewports('lays out cleanly across progress values', (
    tester,
    size,
  ) async {
    for (final value in [-0.2, 0.0, 0.45, 1.0, 1.5]) {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: QuarkBookCountdownLine(progress: value),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      final indicator = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('book_auto_advance_countdown')),
      );
      expect(indicator.value, value.clamp(0.0, 1.0));
      expect(indicator.minHeight, QuarkBookCountdownLine.height);
    }
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: uses primary while running and muted when paused', (
      tester,
    ) async {
      await pumpAt(
        tester,
        const QuarkBookCountdownLine(progress: 0.6),
        brightness: brightness,
      );
      final running = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('book_auto_advance_countdown')),
      );
      expect(running.backgroundColor, tokens.border);
      expect(
        (running.valueColor! as AlwaysStoppedAnimation<Color>).value,
        tokens.primary,
      );

      await pumpAt(
        tester,
        const QuarkBookCountdownLine(progress: 0.6, isPaused: true),
        brightness: brightness,
      );
      final paused = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('book_auto_advance_countdown')),
      );
      expect(paused.backgroundColor, tokens.border);
      expect(
        (paused.valueColor! as AlwaysStoppedAnimation<Color>).value,
        tokens.mutedForeground,
      );
    });
  }

  testWidgets('exposes accessible progress semantics', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpAt(tester, const QuarkBookCountdownLine(progress: 0.72));
      final node = tester.getSemantics(find.byType(QuarkBookCountdownLine));
      expect(node.label, contains('Auto page turn countdown'));
      expect(node.value, '72%');

      await pumpAt(
        tester,
        const QuarkBookCountdownLine(progress: 0.72, isPaused: true),
      );
      final pausedNode = tester.getSemantics(
        find.byType(QuarkBookCountdownLine),
      );
      expect(pausedNode.label, contains('Auto page turn paused'));
    } finally {
      handle.dispose();
    }
  });
}
