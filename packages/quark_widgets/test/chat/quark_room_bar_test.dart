import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The bar shown on every page while in a voice room (#5938).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));

  QuarkRoomBar bar(
    List<String> events, {
    String title = '#general',
    List<String> talkingNames = const ['Ada'],
    bool isMuted = false,
    bool canTalk = true,
    bool isReconnecting = false,
    bool hasOutput = true,
    bool hasMicrophones = false,
    bool isCameraOn = false,
    bool hasCamera = true,
  }) => QuarkRoomBar(
    title: title,
    talkingNames: talkingNames,
    isMuted: isMuted,
    canTalk: canTalk,
    isReconnecting: isReconnecting,
    onMutedChanged: (muted) => events.add('muted $muted'),
    onLeave: () => events.add('leave'),
    onOpen: () => events.add('open'),
    onChooseMicrophone: hasMicrophones ? () => events.add('choose') : null,
    isCameraOn: isCameraOn,
    onCameraChanged: hasCamera ? (on) => events.add('camera $on') : null,
    soundOutput: hasOutput
        ? QuarkBarIconButton(
            key: const ValueKey('output'),
            icon: QuarkIcons.volume_up,
            tooltip: 'Sound output',
            onPressed: () => events.add('output'),
          )
        : null,
  );

  test('names one or two talking, then says several', () {
    expect(QuarkRoomBar.talking(const []), 'Nobody is talking');
    expect(QuarkRoomBar.talking(const ['Ada']), 'Ada is talking');
    expect(
      QuarkRoomBar.talking(const ['Ada', 'Sam']),
      'Ada and Sam are talking',
    );
    expect(
      QuarkRoomBar.talking(const ['Ada', 'Sam', 'Bob']),
      'Several people are talking',
    );
  });

  testBothViewports('fits on one line, and every part does its job', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      Center(child: bar(events, hasOutput: size == wideViewport)),
      size: size,
    );
    expect(find.text('#general'), findsOneWidget);
    expect(find.text('Ada is talking'), findsOneWidget);
    expect(tester.getSize(key('room_bar')).height, lessThan(64));
    // The channel's name is not squeezed out by the controls.
    expect(
      tester.getSize(key('room_bar_open')).width,
      greaterThanOrEqualTo(100),
    );

    await tester.tap(key('room_bar_mute'));
    await tester.tap(key('room_bar_camera'));
    if (size == wideViewport) await tester.tap(key('output'));
    await tester.tap(key('room_bar_leave'));
    await tester.tap(key('room_bar_open'));
    expect(events, [
      'muted true',
      'camera true',
      if (size == wideViewport) 'output',
      'leave',
      'open',
    ]);
    await expectHoldsTogether(tester, size);
  });

  testBothViewports('offers the microphones only to someone who may talk', (
    tester,
    size,
  ) async {
    final events = <String>[];
    for (final (hasOutput, canTalk) in [(false, true), (true, true)]) {
      await pumpAt(
        tester,
        Center(
          child: bar(
            events,
            hasOutput: hasOutput,
            canTalk: canTalk,
            hasMicrophones: true,
          ),
        ),
        size: size,
      );
      await tester.tap(key('room_bar_microphones'));
      await expectHoldsTogether(tester, size);
    }
    expect(events, ['choose', 'choose']);

    await pumpAt(
      tester,
      Center(child: bar(events, canTalk: false, hasMicrophones: true)),
      size: size,
    );
    expect(key('room_bar_microphones'), findsNothing);
  });

  testWidgets('muted has an icon and a word, and unmutes', (tester) async {
    final events = <String>[];
    await pumpAt(tester, Center(child: bar(events, isMuted: true)));
    expect(find.byIcon(QuarkIcons.mic_off), findsOneWidget);
    expect(find.text('Muted'), findsOneWidget);
    await tester.tap(key('room_bar_mute'));
    expect(events, ['muted false']);
  });

  testWidgets('a screen reader hears mute as a switch', (tester) async {
    final handle = tester.ensureSemantics();
    for (final isMuted in [true, false]) {
      final events = <String>[];
      await pumpAt(tester, Center(child: bar(events, isMuted: isMuted)));
      final node = find.semantics.byLabel('Mute microphone');
      expect(
        node.evaluate().single,
        isSemantics(
          label: 'Mute microphone',
          hasToggledState: true,
          isToggled: isMuted,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      tester.semantics.tap(node);
      expect(events, ['muted ${!isMuted}']);
    }
    handle.dispose();
  });

  testWidgets('a screen reader hears whether the camera is on', (tester) async {
    final handle = tester.ensureSemantics();
    for (final (isOn, name) in [
      (true, 'Turn camera off'),
      (false, 'Turn camera on'),
    ]) {
      final events = <String>[];
      await pumpAt(tester, Center(child: bar(events, isCameraOn: isOn)));
      expect(
        tester.getSemantics(find.byTooltip(name)),
        isSemantics(isButton: true, isSelected: isOn, hasTapAction: true),
      );
      await tester.tap(key('room_bar_camera'));
      expect(events, ['camera ${!isOn}']);
    }
    await pumpAt(tester, Center(child: bar([], hasCamera: false)));
    expect(key('room_bar_camera'), findsNothing);
    handle.dispose();
  });

  testWidgets('someone who may not talk is listening, without mute', (
    tester,
  ) async {
    await pumpAt(tester, Center(child: bar([], canTalk: false)));
    expect(find.text('Listening'), findsOneWidget);
    expect(key('room_bar_mute'), findsNothing);
    expect(key('room_bar_camera'), findsNothing);
  });

  testWidgets('reconnecting is shown and announced', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, Center(child: bar([], isReconnecting: true)));
    expect(find.text('Reconnecting'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Ada is talking'), findsNothing);
    expect(
      find.semantics
          .byLabel('Voice in #general. Reconnecting')
          .evaluate()
          .single,
      isSemantics(isLiveRegion: true, isButton: true, hasTapAction: true),
    );

    await pumpAt(tester, Center(child: bar([])));
    expect(
      find.semantics
          .byLabel('Voice in #general. Ada is talking')
          .evaluate()
          .single,
      isSemantics(isLiveRegion: false),
    );
    handle.dispose();
  });

  testWidgets('opens the channel from a keyboard', (tester) async {
    final events = <String>[];
    await pumpAt(tester, Center(child: bar(events)));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(events, ['open']);
  });

  testBothViewports('stacks with the player under the message box', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Column(
        children: [
          const Spacer(),
          QuarkMessageComposer(onSend: (_) {}),
          bar([]),
          MusicMiniPlayer(
            title: 'Ada',
            subtitle: 'Voice message',
            isPlaying: true,
            progress: 0.4,
            onPlayPause: () {},
            onOpen: () {},
            onClose: () {},
          ),
        ],
      ),
      size: size,
    );
    final room = tester.getRect(key('room_bar'));
    expect(
      room.top,
      greaterThanOrEqualTo(
        tester.getRect(find.byType(QuarkMessageComposer)).bottom,
      ),
    );
    expect(
      room.bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(MusicMiniPlayer)).top),
    );
    expect(tester.takeException(), isNull);
  });

  for (final (name, canTalk, isMuted, isReconnecting) in const [
    ('muted', true, true, false),
    ('listening', false, false, false),
    ('reconnecting', true, false, true),
  ]) {
    testTextScales('$name holds together', (tester, size) async {
      await pumpAt(
        tester,
        Center(
          child: bar(
            [],
            title: '#a-channel-with-a-very-long-name',
            canTalk: canTalk,
            isMuted: isMuted,
            isReconnecting: isReconnecting,
          ),
        ),
        size: size,
      );
      await expectHoldsTogether(tester, size);
    });
  }
}
