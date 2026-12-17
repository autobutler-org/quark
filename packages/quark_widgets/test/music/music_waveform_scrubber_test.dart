import 'dart:ui' show SemanticsAction;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/music/music_waveform_scrubber/waveform_painter.dart';

import '../support/pump.dart';

/// The waveform progress bar of a recording: tapping, dragging, the arrow
/// keys and a screen reader all seek, and nothing animates.
void main() {
  const duration = Duration(seconds: 100);
  final peaks = [for (var i = 0; i < 1024; i++) (i % 10) / 10];

  Future<List<Duration>> pumpScrubber(
    WidgetTester tester, {
    Size size = wideViewport,
    Duration position = const Duration(seconds: 20),
    Duration duration = duration,
    bool disableAnimations = false,
  }) async {
    final seeks = <Duration>[];
    await pumpAt(
      tester,
      MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: MusicWaveformScrubber(
              peaks: peaks,
              position: position,
              duration: duration,
              onSeek: seeks.add,
            ),
          ),
        ),
      ),
      size: size,
    );
    return seeks;
  }

  final waveform = find.byKey(const ValueKey('music_waveform'));

  testBothViewports('fits the width at the touch-target height', (
    tester,
    size,
  ) async {
    await pumpScrubber(tester, size: size);

    expect(tester.takeException(), isNull);
    final rect = tester.getRect(waveform);
    expect(rect.width, lessThanOrEqualTo(size.width));
    expect(rect.height, MusicWaveformScrubber.height);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  });

  testBothViewports('a tap seeks to the moment under it', (tester, size) async {
    final seeks = await pumpScrubber(tester, size: size);
    final rect = tester.getRect(waveform);

    await tester.tapAt(rect.centerLeft + Offset(rect.width * 0.75, 0));

    expect(seeks, hasLength(1));
    expect(seeks.single.inMilliseconds, closeTo(75000, 1000));
  });

  testWidgets('a drag seeks as it goes and ends where it was let go', (
    tester,
  ) async {
    final seeks = await pumpScrubber(tester);
    final rect = tester.getRect(waveform);

    final gesture = await tester.startGesture(
      rect.centerLeft + Offset(rect.width * 0.1, 0),
    );
    await gesture.moveBy(Offset(rect.width * 0.2, 0));
    await gesture.moveBy(Offset(rect.width * 0.2, 0));
    await gesture.up();

    expect(seeks, isNotEmpty);
    expect(seeks.last.inMilliseconds, closeTo(50000, 1000));
  });

  testWidgets('the arrow keys step back and forward', (tester) async {
    final seeks = await pumpScrubber(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);

    expect(seeks, const [Duration(seconds: 25), Duration(seconds: 15)]);
  });

  testWidgets('a screen reader reads the time and steps it', (tester) async {
    final handle = tester.ensureSemantics();
    final seeks = await pumpScrubber(
      tester,
      position: const Duration(seconds: 98),
    );

    expect(
      tester.getSemantics(find.bySemanticsLabel('Playback position')),
      matchesSemantics(
        isSlider: true,
        label: 'Playback position',
        value: '1:38',
        increasedValue: '1:40',
        decreasedValue: '1:33',
        hasIncreaseAction: true,
        hasDecreaseAction: true,
        hasFocusAction: true,
        isFocusable: true,
      ),
    );
    final node = find.semantics.byLabel('Playback position');
    tester.semantics.performAction(node, SemanticsAction.increase);
    tester.semantics.performAction(node, SemanticsAction.decrease);

    expect(seeks, const [duration, Duration(seconds: 93)]);
    handle.dispose();
  });

  testWidgets('nothing seeks before the duration is known', (tester) async {
    final seeks = await pumpScrubber(tester, duration: Duration.zero);

    await tester.tap(waveform);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);

    expect(seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing animates, with reduced motion on or off', (
    tester,
  ) async {
    for (final reduced in [false, true]) {
      await pumpScrubber(tester, disableAnimations: reduced);
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
      // A tap moves the playhead at once, with no motion to settle.
      await tester.tap(waveform);
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    }
  });

  test('bars fit the width and each takes the loudest peak it covers', () {
    expect(WaveformPainter.barsFor(5 * 10 - 2), 10);
    expect(WaveformPainter.barPeak([0.1, 0.9, 0.2, 0.3], 0, 2), 0.9);
    expect(WaveformPainter.barPeak([0.1, 0.9, 0.2, 0.3], 1, 2), 0.3);
    // More bars than peaks: each bar shows the peak it falls in.
    expect(WaveformPainter.barPeak([0.4, 0.8], 3, 4), 0.8);
    expect(WaveformPainter.barPeak(const [], 0, 4), 0);
  });
}
