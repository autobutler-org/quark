import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The voice memo recorder: a loader while the microphone gets ready and
/// while the memo saves, the time and Stop and save while recording, and the
/// caller's explanation with Try again when blocked.
void main() {
  final time = find.byKey(const ValueKey('voice_memo_time'));
  final stop = find.byKey(const ValueKey('voice_memo_stop'));
  final discard = find.byKey(const ValueKey('voice_memo_discard'));
  final retry = find.byKey(const ValueKey('voice_memo_retry'));
  final close = find.byKey(const ValueKey('voice_memo_close'));

  const denied =
      "Quark can't hear you yet. To record, open your phone's Settings, find "
      'Quark, turn on Microphone, then come back and try again.';

  Future<List<String>> pump(
    WidgetTester tester,
    VoiceMemoRecorderStatus status, {
    Duration elapsed = Duration.zero,
    String? message,
    Size size = wideViewport,
    bool reduceMotion = false,
  }) async {
    final calls = <String>[];
    final panel = VoiceMemoRecorderPanel(
      status: status,
      elapsed: elapsed,
      message: message,
      onStop: () => calls.add('stop'),
      onCancel: () => calls.add('cancel'),
      onRetry: () => calls.add('retry'),
    );
    await pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reduceMotion),
          child: SingleChildScrollView(child: panel),
        ),
      ),
      size: size,
    );
    return calls;
  }

  for (final status in [
    VoiceMemoRecorderStatus.starting,
    VoiceMemoRecorderStatus.saving,
  ]) {
    testBothViewports('shows a loader and no actions while ${status.name}', (
      tester,
      size,
    ) async {
      await pump(tester, status, size: size);

      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(stop, findsNothing);
      expect(retry, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the loader still shows under reduced motion', (tester) async {
    await pump(tester, VoiceMemoRecorderStatus.starting, reduceMotion: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows the time recorded with Stop and Discard', (
    tester,
    size,
  ) async {
    await pump(
      tester,
      VoiceMemoRecorderStatus.recording,
      elapsed: const Duration(minutes: 1, seconds: 5),
      size: size,
    );

    expect(tester.widget<Text>(time).data, '1:05');
    expect(find.text('Recording'), findsOneWidget);
    expect(stop, findsOneWidget);
    expect(discard, findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a recording past an hour shows its hours', (tester) async {
    await pump(
      tester,
      VoiceMemoRecorderStatus.recording,
      elapsed: const Duration(hours: 1, minutes: 2, seconds: 9),
    );

    expect(tester.widget<Text>(time).data, '1:02:09');
  });

  testWidgets('a screen reader hears the time in words', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(
      tester,
      VoiceMemoRecorderStatus.recording,
      elapsed: const Duration(minutes: 1, seconds: 1),
    );

    expect(find.bySemanticsLabel('Recorded so far'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Recorded so far')).value,
      '1 minute 1 second',
    );
    semantics.dispose();
  });

  testWidgets('Stop and Discard call out', (tester) async {
    final calls = await pump(tester, VoiceMemoRecorderStatus.recording);

    await tester.tap(stop);
    await tester.tap(discard);

    expect(calls, ['stop', 'cancel']);
  });

  testBothViewports('blocked shows the explanation with Try again', (
    tester,
    size,
  ) async {
    await pump(
      tester,
      VoiceMemoRecorderStatus.blocked,
      message: denied,
      size: size,
    );

    expect(find.text(denied), findsOneWidget);
    expect(retry, findsOneWidget);
    expect(close, findsOneWidget);
    expect(stop, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Try again and Close call out', (tester) async {
    final calls = await pump(
      tester,
      VoiceMemoRecorderStatus.blocked,
      message: denied,
    );

    await tester.tap(retry);
    await tester.tap(close);

    expect(calls, ['retry', 'cancel']);
  });
}
