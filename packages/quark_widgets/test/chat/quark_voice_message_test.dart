import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A voice message in the thread (#5837).
void main() {
  const voice = ChatVoiceItem(
    duration: Duration(seconds: 65),
    levels: [0.1, 0.9, 0.4],
  );
  Finder key(String value) => find.byKey(ValueKey(value));

  Future<List<String>> pumpVoice(
    WidgetTester tester, {
    Size size = wideViewport,
    Duration position = Duration.zero,
    bool isPlaying = false,
    bool isLoading = false,
  }) async {
    final events = <String>[];
    await pumpAt(
      tester,
      QuarkVoiceMessage(
        id: 'v',
        voice: voice,
        position: position,
        isPlaying: isPlaying,
        isLoading: isLoading,
        onTogglePlay: () => events.add('toggle'),
        onSeek: (to) => events.add('seek ${to.inSeconds}'),
      ),
      size: size,
    );
    return events;
  }

  testBothViewports('shows its length and plays', (tester, size) async {
    final events = await pumpVoice(tester, size: size);
    expect(find.text('1:05'), findsOneWidget);
    await tester.tap(key('voice_message_play_v'));
    expect(events, ['toggle']);
    expect(find.byTooltip('Play voice message'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows where it is, and pauses', (tester) async {
    await pumpVoice(
      tester,
      position: const Duration(seconds: 7),
      isPlaying: true,
    );
    expect(find.text('0:07'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsOneWidget);
  });

  testWidgets('dragging the waveform seeks', (tester) async {
    final events = await pumpVoice(tester);
    final wave = tester.getRect(key('voice_message_wave_v'));
    final finger = await tester.startGesture(wave.centerLeft);
    await finger.moveBy(const Offset(30, 0));
    await finger.moveTo(wave.center);
    await finger.up();
    expect(events.last, 'seek 32');
  });

  testWidgets('a loader stands in for the button while it is fetched', (
    tester,
  ) async {
    await pumpVoice(tester, isLoading: true);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(key('voice_message_play_v'), findsNothing);
  });

  test('levels and length make it equal', () {
    expect(
      voice,
      ChatVoiceItem(
        duration: const Duration(seconds: 65),
        levels: [0.1, 0.9, 0.4].toList(),
      ),
    );
    expect(ChatVoiceItem.clock(const Duration(seconds: 3729)), '1:02:09');
  });

  testWidgets('while a range is picked the whole row picks it', (tester) async {
    final semantics = tester.ensureSemantics();
    final events = <String>[];
    await pumpAt(
      tester,
      QuarkVoiceMessage(
        id: 'v',
        voice: voice,
        onTogglePlay: () => events.add('toggle'),
        onSeek: (_) => events.add('seek'),
        onPick: () => events.add('pick'),
        isPicked: true,
      ),
    );
    await tester.tapAt(tester.getCenter(key('voice_message_play_v')));
    await tester.tapAt(tester.getCenter(key('voice_message_wave_v')));
    expect(events, ['pick', 'pick']);
    // One stop for the keyboard: the row, not the controls in it.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(events, ['pick', 'pick', 'pick']);
    expect(
      tester.getSemantics(key('voice_message_v')),
      isSemantics(
        label: 'Voice message',
        isButton: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });
}
