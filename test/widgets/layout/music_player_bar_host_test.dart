import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_room_device.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/chat/show_chat_microphones_sheet.dart';
import 'package:quark/widgets/layout/music_player_bar_host.dart';
import 'package:quark/widgets/layout/tooltip_headroom.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_rooms.dart';
import '../../support/fake_media_session.dart';
import '../../support/fake_music_engine.dart';
import '../../support/pump.dart';

/// #4764: the mini player bar sits under every page while something is
/// queued, out of the full player's way, and the pages keep their state as
/// it comes and goes.
void main() {
  const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One', artist: 'Ann');
  const two = MusicTrack(relPath: 'Music/two.mp3', title: 'Two');
  late PlayQueueController queue;
  late MusicPlayerController player;
  late List<MusicTrack> opened;
  late FakeMusicEngine voiceEngine;
  late ChatVoicePlayerController voice;
  late List<ChatVoiceTrack> openedVoices;
  late Set<String> broken;
  late FakeChatRooms rooms;
  late List<int> openedRooms;

  setUp(() {
    queue = PlayQueueController(owner: () => 'ann');
    player = MusicPlayerController(queue: queue);
    opened = [];
    voiceEngine = FakeMusicEngine();
    openedVoices = [];
    broken = {};
    rooms = FakeChatRooms();
    openedRooms = [];
    voice = ChatVoicePlayerController(
      newEngine: () => voiceEngine,
      music: player,
      mediaSession: FakeMediaSession(),
      openTrack: (track) => broken.contains(track.file.id)
          ? Stream.error(StateError('gone'))
          : const Stream.empty(),
      openMedia:
          ({
            required String name,
            required String mime,
            required Stream<List<int>> plaintext,
          }) async {
            await plaintext.drain<void>();
            return (uri: Uri.parse('mem:$name'), release: () async {});
          },
    );
  });

  tearDown(() {
    AppSettings.instance.chatVoiceSpeed.value = 1;
    voice.dispose();
    player.dispose();
  });

  ChatVoiceTrack message(String id, String author) => ChatVoiceTrack(
    channelId: 1,
    messageId: 7,
    author: author,
    file: ChatOpenAttachment(
      id: id,
      name: id,
      mime: 'audio/mp4',
      size: 0,
      key: Uint8List(32),
      nonce: Uint8List(16),
      voice: const ChatVoiceItem(duration: Duration(seconds: 10)),
    ),
  );

  Future<void> playVoices(WidgetTester tester) async {
    unawaited(
      voice.play('a', () async => [message('a', 'ada'), message('b', 'bob')]),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(voice.isPlaying('a'), isTrue);
  }

  Future<void> pumpHost(WidgetTester tester, {Size size = narrowViewport}) =>
      pumpApp(
        tester,
        const _Counter(),
        size: size,
        brightness: Brightness.light,
        scaffold: true,
        builder: (context, child) => MusicPlayerBarHost(
          player: player,
          onOpen: opened.add,
          voice: voice,
          onOpenVoice: openedVoices.add,
          rooms: rooms,
          onOpenRoom: openedRooms.add,
          onChooseMicrophone: () => unawaited(
            showChatMicrophonesSheet(
              tester.element(find.byType(_Counter)),
              rooms: rooms,
            ),
          ),
          video: VideoWindowController.instance,
          child: child!,
        ),
      );

  final bar = find.byKey(const ValueKey('music_player_bar'));

  testWidgets('shows nothing until something is queued', (tester) async {
    await pumpHost(tester);

    expect(bar, findsNothing);
  });

  testBothViewports('shows the track, and opens the full player on it', (
    tester,
    size,
  ) async {
    queue.playFrom([one, two], one);
    await pumpHost(tester, size: size);

    expect(bar, findsOneWidget);
    expect(find.text('One'), findsOneWidget);
    expect(find.text('Ann'), findsOneWidget);
    final next = tester.widget<IconButton>(
      find.byKey(const ValueKey('music_mini_player_next')),
    );
    expect(next.onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('music_mini_player')));
    expect(opened, [one]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the page keeps its state as the bar comes and goes', (
    tester,
  ) async {
    await pumpHost(tester);
    await tester.tap(find.text('0'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    queue.playFrom([one], one);
    await tester.pump();
    expect(bar, findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    await player.close();
    await tester.pump();
    expect(bar, findsNothing);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('stays out of the full player\'s way', (tester) async {
    queue.playFrom([one], one);
    await pumpHost(tester);

    player.openView();
    await tester.pump();
    expect(bar, findsNothing);

    player.closeView();
    await tester.pump();
    expect(bar, findsOneWidget);
  });

  testWidgets('stays out of the keyboard\'s way', (tester) async {
    queue.playFrom([one], one);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await pumpHost(tester);

    expect(bar, findsNothing);
  });

  group('a voice message (#5838)', () {
    final voiceBar = find.byKey(const ValueKey('chat_voice_bar'));
    Finder key(String name) => find.byKey(ValueKey('music_mini_player$name'));

    testBothViewports('shows whose it is, and every button works', (
      tester,
      size,
    ) async {
      await pumpHost(tester, size: size);
      await playVoices(tester);
      expect(voiceBar, findsOneWidget);
      expect(find.text('ada'), findsOneWidget);
      expect(find.text('Voice message'), findsOneWidget);
      expect(tester.takeException(), isNull);

      voiceEngine.position = const Duration(seconds: 5);
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.5,
      );

      await tester.tap(key('_speed'));
      await tester.pump();
      expect(find.text('1.5×'), findsOneWidget);
      await tester.tap(key('_play'));
      await tester.pump();
      expect(voice.playing, isFalse);
      expect(voiceBar, findsOneWidget);
      await tester.tap(key(''));
      expect(openedVoices.single.messageId, 7);
      await tester.tap(key('_next'));
      await tester.pumpAndSettle();
      expect(find.text('bob'), findsOneWidget);
      expect(tester.widget<IconButton>(key('_next')).onPressed, isNull);
      await tester.tap(key('_close'));
      await tester.pumpAndSettle();
      expect(voiceBar, findsNothing);
    });

    testWidgets('says that one was skipped', (tester) async {
      broken = {'b'};
      await pumpHost(tester);
      await playVoices(tester);
      voiceEngine.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text(Errors.voiceMessagesSkipped(1)), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(ChatVoicePlayerController.noticeTime);
      await tester.pump();
      expect(voiceBar, findsNothing);
    });

    testWidgets('takes the place of paused music, and gives it back', (
      tester,
    ) async {
      queue.playFrom([one], one);
      await pumpHost(tester);
      await playVoices(tester);
      expect(voiceBar, findsOneWidget);
      expect(bar, findsNothing);
      await voice.close();
      await tester.pump();
      expect(bar, findsOneWidget);
    });

    testWidgets('a screen reader hears what each part does', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpHost(tester);
      await playVoices(tester);
      expect(
        tester.getSemantics(key('')),
        isSemantics(isButton: true, hasTapAction: true),
      );
      expect(find.bySemanticsLabel(RegExp('Go to message')), findsOneWidget);
      expect(find.byTooltip('Pause'), findsOneWidget);
      expect(find.byTooltip('Next'), findsOneWidget);
      expect(find.byTooltip('Playback speed'), findsOneWidget);
      expect(find.byTooltip('Stop'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('Tab reaches it from the page, and Enter works it', (
      tester,
    ) async {
      await pumpHost(tester, size: wideViewport);
      await playVoices(tester);
      final pause = find.descendant(
        of: key('_play'),
        matching: find.byIcon(QuarkIcons.pause),
      );
      bool onPause() =>
          FocusManager.instance.primaryFocus?.context != null &&
          find
              .ancestor(
                of: pause,
                matching: find.byElementPredicate(
                  (e) => e == FocusManager.instance.primaryFocus!.context,
                ),
              )
              .evaluate()
              .isNotEmpty;
      for (var i = 0; i < 10 && !onPause(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(onPause(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(voice.playing, isFalse);
    });
  });

  group('the voice room bar', () {
    void enter() => rooms.change(
      () => rooms
        ..phase = ChatRoomPhase.inside
        ..channelId = 7
        ..title = '#kitchen'
        ..talkingNames = ['Ada'],
    );

    for (final size in [narrowViewport, wideViewport]) {
      testWidgets('sits above the music while in a room at $size', (
        tester,
      ) async {
        tester.view.padding = tester.view.viewPadding = const FakeViewPadding(
          bottom: 34,
        );
        addTearDown(tester.view.reset);
        await pumpHost(tester, size: size);
        expect(find.byKey(const ValueKey('room_bar')), findsNothing);
        await tester.tap(find.byType(_Counter));

        enter();
        await tester.pump();
        final bar = find.byKey(const ValueKey('room_bar'));
        expect(find.text('#kitchen'), findsOneWidget);
        expect(find.text('Ada is talking'), findsOneWidget);
        expect(
          tester.getBottomLeft(bar).dy,
          size.height - 34 / tester.view.devicePixelRatio,
        );

        queue.playFrom([one], one);
        await tester.pump();
        expect(
          tester.getBottomLeft(bar).dy,
          tester.getTopLeft(find.byKey(const ValueKey('music_player_bar'))).dy,
        );

        rooms.change(() => rooms.phase = ChatRoomPhase.out);
        await tester.pump();
        expect(bar, findsNothing);
        expect(find.text('1'), findsOneWidget, reason: 'the page kept state');
        expect(tester.takeException(), isNull);
      });
    }

    // The bars' own overlay was no taller than they are, so a tooltip found
    // no room in it and showed below the bottom of the screen.
    for (final size in [narrowViewport, wideViewport]) {
      testWidgets('tooltips show above their buttons at $size', (tester) async {
        enter();
        queue.playFrom([one, two], one);
        await pumpHost(tester, size: size);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        for (final key in ['room_bar_leave', 'music_mini_player_next']) {
          final button = find.byKey(ValueKey(key));
          await mouse.moveTo(tester.getCenter(button));
          await tester.pump(const Duration(seconds: 1));
          final message = find.text(
            key == 'room_bar_leave' ? 'Leave voice' : 'Next',
          );
          expect(message, findsOneWidget);
          final shown = tester.getRect(message);
          expect(shown.bottom, lessThan(tester.getCenter(button).dy));
          expect(shown.top, greaterThan(0));
          await mouse.moveTo(Offset.zero);
          await tester.pumpAndSettle();
        }
      });
    }

    testWidgets('the page right above the bar still takes taps', (
      tester,
    ) async {
      enter();
      await pumpHost(tester);
      final bar = tester.getRect(find.byKey(const ValueKey('room_bar')));
      expect(bar.bottom, narrowViewport.height);
      expect(
        tester
            .hitTestOnBinding(bar.topCenter - const Offset(0, 4))
            .path
            .any((hit) => hit.target is RenderTooltipHeadroom),
        isFalse,
      );
    });

    testBothViewports('lists the microphones and picks one', (
      tester,
      size,
    ) async {
      await pumpHost(tester, size: size);
      enter();
      await tester.pump();
      final button = find.byKey(const ValueKey('room_bar_microphones'));
      expect(button, findsNothing, reason: 'nothing to choose');

      const usb = ChatRoomMicrophone(id: 'usb', name: 'USB Headset');
      const cam = ChatRoomMicrophone(id: 'cam', name: 'Webcam');
      rooms.change(() => rooms.microphones = const [usb, cam]);
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(rooms.microphoneRefreshes, 1);
      expect(find.text('System default'), findsOneWidget);
      expect(find.text('USB Headset'), findsOneWidget);

      // The list follows what is plugged in.
      rooms.change(() => rooms.microphones = const [cam]);
      await tester.pump();
      expect(find.text('USB Headset'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('microphone_cam')));
      await tester.pumpAndSettle();
      expect(rooms.calls, ['microphone cam']);
      expect(find.text('System default'), findsNothing);
    });

    testWidgets('turns the camera on and off (#5845)', (tester) async {
      await pumpHost(tester);
      enter();
      await tester.pump();
      final button = find.byKey(const ValueKey('room_bar_camera'));
      expect(button, findsNothing, reason: 'the Quark carries none');
      rooms.change(() => rooms.offersCamera = true);
      await tester.pump();
      await tester.tap(button);
      rooms.change(() => rooms.isCameraOn = true);
      await tester.pump();
      await tester.tap(button);
      expect(rooms.calls, ['camera true', 'camera false']);
    });

    testWidgets('opens, mutes and leaves', (tester) async {
      await pumpHost(tester);
      enter();
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('room_bar_open')));
      expect(openedRooms, [7]);
      await tester.tap(find.byKey(const ValueKey('room_bar_mute')));
      await tester.tap(find.byKey(const ValueKey('room_bar_leave')));
      expect(rooms.calls, ['muted true', 'leave']);

      rooms.change(() => rooms.phase = ChatRoomPhase.reconnecting);
      await tester.pump();
      expect(find.text('Reconnecting'), findsOneWidget);
    });

    testBothViewports('moves the sound on to the next output', (
      tester,
      size,
    ) async {
      await pumpHost(tester, size: size);
      enter();
      await tester.pump();
      final output = find.byKey(const ValueKey('room_bar_output'));
      expect(output, findsNothing, reason: 'only a speaker');

      rooms.change(
        () => rooms.outputs = [ChatRoomOutput.speaker, ChatRoomOutput.earpiece],
      );
      await tester.pump();
      expect(
        tester.widget<QuarkBarIconButton>(output).tooltip,
        'Sound: speaker. Switch to earpiece',
      );
      await tester.tap(output);

      rooms.change(
        () => rooms
          ..outputs = [ChatRoomOutput.headset, ChatRoomOutput.speaker]
          ..output = ChatRoomOutput.speaker,
      );
      await tester.pump();
      await tester.tap(output);
      expect(rooms.calls, ['output earpiece', 'output headset']);
      expect(tester.takeException(), isNull);
    });
  });
}

/// A page with state of its own: a count that goes up when tapped.
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _count = 0;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => setState(() => _count++),
    child: Text('$_count'),
  );
}
