import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Compact on-screen controls for Read Aloud (#4912): renders previous/next
/// sentence, play/pause, speed picker, sleep timer, voice picker, stop, and
/// error/retry at narrow and wide viewports, honors tokens, and clears tap-
/// target and text-scale checks.
void main() {
  Widget bar({
    bool isPlaying = true,
    double speed = 1.0,
    Duration? sleepRemaining,
    bool sleepAtChapterEnd = false,
    VoidCallback? onPreviousSentence,
    VoidCallback? onTogglePlayPause,
    VoidCallback? onNextSentence,
    ValueChanged<double>? onSpeedSelected,
    ValueChanged<Duration>? onSleepAfter,
    VoidCallback? onSleepAtChapterEnd,
    VoidCallback? onSleepOff,
    VoidCallback? onOpenVoices,
    VoidCallback? onStop,
    String? error,
    VoidCallback? onRetry,
  }) => Center(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: QuarkBookReadAloudBar(
        isPlaying: isPlaying,
        speed: speed,
        sleepRemaining: sleepRemaining,
        sleepAtChapterEnd: sleepAtChapterEnd,
        onPreviousSentence: onPreviousSentence,
        onTogglePlayPause: onTogglePlayPause ?? () {},
        onNextSentence: onNextSentence,
        onSpeedSelected: onSpeedSelected ?? (_) {},
        onSleepAfter: onSleepAfter ?? (_) {},
        onSleepAtChapterEnd: onSleepAtChapterEnd,
        onSleepOff: onSleepOff ?? () {},
        onOpenVoices: onOpenVoices,
        onStop: onStop ?? () {},
        error: error,
        onRetry: onRetry,
      ),
    ),
  );

  testBothViewports('lays out without overflow in playing and paused states', (
    tester,
    size,
  ) async {
    for (final playing in [true, false]) {
      await pumpAt(
        tester,
        bar(
          isPlaying: playing,
          sleepRemaining: playing ? const Duration(minutes: 15) : null,
          onPreviousSentence: () {},
          onNextSentence: () {},
          onSleepAtChapterEnd: () {},
          onOpenVoices: () {},
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('book_read_aloud_bar')), findsOneWidget);
      expect(
        find.byIcon(playing ? QuarkIcons.pause : QuarkIcons.play_arrow),
        findsOneWidget,
      );
    }
  });

  testWidgets('fires callbacks and emits documented keys', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      bar(
        onPreviousSentence: () => events.add('prev'),
        onTogglePlayPause: () => events.add('toggle'),
        onNextSentence: () => events.add('next'),
        onSpeedSelected: (s) => events.add('speed:$s'),
        onSleepAfter: (d) => events.add('sleep:${d.inMinutes}'),
        onSleepAtChapterEnd: () => events.add('sleep:chapter'),
        onOpenVoices: () => events.add('voices'),
        onStop: () => events.add('stop'),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('book_read_aloud_previous')));
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_play_pause')));
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_next')));
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_voice')));
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_stop')));
    await tester.pump();

    // Open speed picker and choose 1.5x.
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_speed')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('playback_speed_1.5')));
    await tester.pumpAndSettle();

    // Open sleep timer menu and choose End of chapter.
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_sleep')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music_sleep_chapter_end')));
    await tester.pumpAndSettle();

    expect(events, [
      'prev',
      'toggle',
      'next',
      'voices',
      'stop',
      'speed:1.5',
      'sleep:chapter',
    ]);
  });

  testWidgets('renders error message and retry button when supplied', (
    tester,
  ) async {
    var retried = false;
    await pumpAt(
      tester,
      bar(
        isPlaying: false,
        error: "Can't load the next chapter while offline.",
        onRetry: () => retried = true,
      ),
    );

    expect(find.byKey(const ValueKey('book_read_aloud_error')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_retry')));
    await tester.pump();
    expect(retried, isTrue);
  });

  testWidgets('shows chapter badge and Turn off timer when sleepAtChapterEnd', (
    tester,
  ) async {
    var turnedOff = false;
    await pumpAt(
      tester,
      bar(
        sleepAtChapterEnd: true,
        onSleepAtChapterEnd: () {},
        onSleepOff: () => turnedOff = true,
      ),
    );
    expect(find.text('Chapter'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('book_read_aloud_sleep')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music_sleep_off')));
    await tester.pumpAndSettle();
    expect(turnedOff, isTrue);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: colors come from tokens', (tester) async {
      await pumpAt(
        tester,
        bar(
          onPreviousSentence: () {},
          onNextSentence: () {},
          onOpenVoices: () {},
        ),
        brightness: brightness,
      );
      final material = tester.widget<Material>(
        find.byKey(const ValueKey('book_read_aloud_bar')),
      );
      expect(material.color, tokens.card);
    });
  }

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      bar(
        onPreviousSentence: () {},
        onNextSentence: () {},
        onSleepAtChapterEnd: () {},
        onOpenVoices: () {},
      ),
      size: size,
    );
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together at large text scales', (tester, size) async {
    await pumpAt(
      tester,
      bar(
        speed: 1.75,
        sleepRemaining: const Duration(minutes: 30),
        onPreviousSentence: () {},
        onNextSentence: () {},
        onSleepAtChapterEnd: () {},
        onOpenVoices: () {},
      ),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
