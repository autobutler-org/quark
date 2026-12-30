import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/chat_voice_range_controller.dart';
import 'package:quark/controllers/chat_voice_recorder_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';
import '../support/fake_chat_rooms.dart';
import '../support/fake_media_session.dart';
import '../support/fake_music_engine.dart';
import '../support/fake_voice_message_recorder.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// Recording, keeping, sending and playing voice messages on the chat page
/// (#5837).
void main() {
  const wide = Size(1280, 800);
  const narrow = Size(360, 640);

  Finder key(String value) => find.byKey(ValueKey(value));
  final mic = key('message_composer_record');
  final send = key('message_composer_send');
  final bar = key('message_composer_recording');
  final staged = key('chat_attachment_staged');

  late FakeVoiceMessageRecorder recorder;

  setUp(() => recorder = FakeVoiceMessageRecorder());

  Future<(GoRouter, FakeChat)> pumpChat(
    WidgetTester tester, {
    Size size = wide,
    FakeChat? chat,
    bool isSupported = true,
    ChatVoiceRangeController? voiceRange,
    ChatVoicePlayerController? player,
    FakeChatRooms? rooms,
  }) async {
    ChatController.clearSessionDrafts();
    addTearDown(() {
      ChatController.clearSessionDrafts();
      AppSettings.instance.clearApps();
    });
    setViewport(tester, size);
    final fake = chat ?? FakeChat();
    Page<void> page(BuildContext context, GoRouterState state) =>
        MaterialPage<void>(
          key: ChatPage.pageKey,
          child: ChatPage(
            channelId: state.pathParameters['channelId'],
            controller: fake.controller,
            voiceRecorder: ChatVoiceRecorderController(
              newRecorder: () => recorder,
              isSupported: isSupported,
              isInRoom: () => rooms?.isIn ?? false,
            ),
            rooms: rooms,
            voiceRange: voiceRange,
            voicePlayer: player,
          ),
        );
    final router = GoRouter(
      initialLocation: '/chat/general',
      routes: [
        GoRoute(path: '/files', builder: (_, _) => const SizedBox()),
        GoRoute(path: AppRoutes.chat, pageBuilder: page),
        GoRoute(path: '${AppRoutes.chat}/:channelId', pageBuilder: page),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    return (router, fake);
  }

  Future<void> record(WidgetTester tester) async {
    await tester.tap(mic);
    await tester.pumpAndSettle();
    recorder.hear(0.5);
    await tester.pump();
    expect(bar, findsOneWidget);
  }

  for (final (name, size) in [('phone', narrow), ('desktop', wide)]) {
    testWidgets('a tap records and Send sends it, on a $name', (tester) async {
      final (_, chat) = await pumpChat(tester, size: size);
      await record(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(send);
      await tester.pumpAndSettle();

      expect(chat.opened[1]!.sentVoices, hasLength(1));
      expect(bar, findsNothing);
      expect(staged, findsNothing);
      expect(mic, findsOneWidget);
    });
  }

  testWidgets('Discard sends nothing and keeps nothing', (tester) async {
    final (_, chat) = await pumpChat(tester);
    await record(tester);
    await tester.tap(key('message_composer_record_discard'));
    await tester.pumpAndSettle();

    expect(bar, findsNothing);
    expect(staged, findsNothing);
    expect(chat.opened[1]!.sentVoices, isEmpty);
  });

  testWidgets('switching channels keeps the recording in its own', (
    tester,
  ) async {
    final (router, chat) = await pumpChat(tester);
    await record(tester);
    router.go('/chat/2');
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(staged, findsNothing);

    router.go('/chat/1');
    await tester.pumpAndSettle();
    expect(staged, findsOneWidget);
    expect(find.text('Voice message'), findsOneWidget);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(chat.opened[1]!.sentVoices, hasLength(1));
    expect(staged, findsNothing);
  });

  testWidgets('on a phone, going back to the list keeps it too', (
    tester,
  ) async {
    final (router, _) = await pumpChat(tester, size: narrow);
    await record(tester);
    router.go('/chat');
    await tester.pumpAndSettle();
    expect(recorder.calls, contains('stop'));

    router.go('/chat/1');
    await tester.pumpAndSettle();
    expect(staged, findsOneWidget);
  });

  testWidgets('the app going to the background keeps it', (tester) async {
    await pumpChat(tester);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await record(tester);
    // Asking for the microphone does this much.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(bar, findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(bar, findsNothing);
    expect(staged, findsOneWidget);
  });

  testWidgets('a failed send says so and keeps it', (tester) async {
    final (_, chat) = await pumpChat(tester);
    chat.opened[1]!.onSendAttachment = () async => throw StateError('no');
    await record(tester);
    await tester.tap(send);
    await tester.pumpAndSettle();

    expect(find.textContaining("Couldn't send the voice message"), findsOne);
    expect(staged, findsOneWidget);
  });

  testWidgets('a refused microphone says how to allow it', (tester) async {
    recorder.granted = false;
    await pumpChat(tester);
    await tester.tap(mic);
    await tester.pumpAndSettle();

    expect(
      find.text(Errors.voiceMessageMicrophoneDenied(web: false)),
      findsOneWidget,
    );
    expect(bar, findsNothing);
  });

  testWidgets('where recording is not supported there is no microphone', (
    tester,
  ) async {
    await pumpChat(tester, isSupported: false);
    expect(mic, findsNothing);
    expect(send, findsOneWidget);
  });

  group('voice rooms (#5943)', () {
    testWidgets('joining while recording asks, and keeps the recording', (
      tester,
    ) async {
      final rooms = FakeChatRooms();
      final (_, chat) = await pumpChat(tester, rooms: rooms);
      await record(tester);
      await tester.tap(key('room_button'));
      await tester.pumpAndSettle();
      expect(find.text('Stop recording and join voice?'), findsOneWidget);
      await tester.tap(key('join_room_recording_cancel'));
      await tester.pumpAndSettle();
      expect(rooms.calls, isEmpty);
      expect(bar, findsOneWidget, reason: 'still recording');

      await tester.tap(key('room_button'));
      await tester.pumpAndSettle();
      await tester.tap(key('join_room_recording_confirm'));
      await tester.pumpAndSettle();
      expect(rooms.calls, ['join 1 #general']);
      expect(recorder.calls, isNot(contains('cancel')));
      expect(bar, findsNothing);
      expect(staged, findsOneWidget);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(chat.opened[1]!.sentVoices, hasLength(1));
    });

    testWidgets('so does Join on a message saying someone is in voice', (
      tester,
    ) async {
      final chat = FakeChat();
      chat.channels.add(
        const ChatChannel(
          id: 9,
          name: '',
          isPrivate: true,
          kind: ChatChannel.directKind,
          permissions: {
            ChatPermission.readMessages,
            ChatPermission.sendMessages,
            ChatPermission.attachFiles,
          },
        ),
      );
      chat.entries[9] = [
        ChatTimelineMessage(
          message: ChatMessage(
            id: 5,
            channelId: 9,
            authorId: 8,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10),
          ),
          state: ChatMessageState.ready,
          text: 'bob is in voice',
          inVoice: true,
        ),
      ];
      final rooms = FakeChatRooms();
      final (router, _) = await pumpChat(tester, chat: chat, rooms: rooms);
      router.go('/chat/9');
      await tester.pumpAndSettle();
      await record(tester);
      await tester.tap(key('message_join_room_5'));
      await tester.pumpAndSettle();
      expect(rooms.calls, isEmpty);
      await tester.tap(key('join_room_recording_confirm'));
      await tester.pumpAndSettle();
      expect(rooms.calls.single, startsWith('join 9 '));
      expect(recorder.calls, isNot(contains('cancel')));
      expect(staged, findsOneWidget);
    });

    testWidgets('in one, the microphone says why it is off', (tester) async {
      final rooms = FakeChatRooms()
        ..phase = ChatRoomPhase.inside
        ..channelId = 2;
      await pumpChat(tester, rooms: rooms);
      await tester.tap(mic);
      await tester.pumpAndSettle();
      expect(find.text(Errors.voiceRoomHasMicrophone), findsOneWidget);
      expect(bar, findsNothing);
      expect(recorder.calls, isEmpty);
    });
  });

  // #5838
  testWidgets('one press plays all 20 in a row, on past the channel and out '
      'of Chat, and stops at a text', (tester) async {
    ChatTimelineMessage message(int id, {bool voice = true}) =>
        ChatTimelineMessage(
          message: ChatMessage(
            id: id,
            channelId: 1,
            authorId: id.isEven ? 8 : 9,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10, id),
          ),
          state: ChatMessageState.ready,
          text: voice ? '' : 'text',
          attachments: [
            if (voice)
              ChatOpenAttachment(
                id: 'v$id',
                name: 'Voice message.m4a',
                mime: 'audio/mp4',
                size: 3,
                key: Uint8List(32),
                nonce: Uint8List(16),
                voice: const ChatVoiceItem(
                  duration: Duration(seconds: 65),
                  levels: [0.2, 1],
                ),
              ),
          ],
        );
    final chat = FakeChat();
    chat.entries[1] = [
      for (var id = 1; id <= 20; id++) message(id),
      message(21, voice: false),
      message(22),
    ];
    final engine = FakeMusicEngine();
    final player = ChatVoicePlayerController(
      newEngine: () => engine,
      mediaSession: FakeMediaSession(),
      openTrack: (_) => const Stream.empty(),
      openMedia:
          ({
            required String name,
            required String mime,
            required Stream<List<int>> plaintext,
          }) async => (uri: Uri.parse('mem:$name'), release: () async {}),
    );
    addTearDown(player.dispose);
    final (router, _) = await pumpChat(
      tester,
      chat: chat,
      player: player,
      size: const Size(1280, 4000),
    );
    expect(find.text('Voice message.m4a'), findsNothing);
    await tester.tap(key('voice_message_play_v1'));
    await tester.pump();
    await tester.pump();
    expect(player.isPlaying('v1'), isTrue);

    router.go('/chat/2');
    await tester.pumpAndSettle();
    expect(player.isPlaying('v1'), isTrue);
    router.go('/files');
    await tester.pumpAndSettle();
    expect(find.byType(ChatPage), findsNothing);

    final played = [player.track!.messageId];
    while (player.hasNext) {
      engine.advance();
      await tester.pump();
      await tester.pump();
      expect(player.playing, isTrue);
      played.add(player.track!.messageId);
    }
    expect(played, [for (var id = 1; id <= 20; id++) id]);
    expect(engine.loads, hasLength(1));
    engine.complete();
    await tester.pump();
    expect(player.track, isNull);
  });

  testWidgets('one that will not open says so', (tester) async {
    final chat = FakeChat();
    final player = ChatVoicePlayerController(
      newEngine: FakeMusicEngine.new,
      mediaSession: FakeMediaSession(),
      openTrack: (_) => Stream.error(StateError('gone')),
    );
    addTearDown(player.dispose);
    chat.entries[1] = [
      ChatTimelineMessage(
        message: ChatMessage(
          id: 20,
          channelId: 1,
          authorId: 8,
          keyVersion: 1,
          ciphertext: null,
          createdAt: DateTime.utc(2026, 9, 25, 10),
        ),
        state: ChatMessageState.ready,
        attachments: [
          ChatOpenAttachment(
            id: 'v',
            name: 'Voice message.m4a',
            mime: 'audio/mp4',
            size: 3,
            key: Uint8List(32),
            nonce: Uint8List(16),
            voice: const ChatVoiceItem(duration: Duration(seconds: 65)),
          ),
        ],
      ),
    ];
    await pumpChat(tester, chat: chat, player: player);
    await tester.runAsync(() async {
      await tester.tap(key('voice_message_play_v'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    expect(find.textContaining("Couldn't play the voice message"), findsOne);
  });

  group('saving a range as one file (#5839)', () {
    ChatTimelineMessage message(int id, {bool isVoice = true}) =>
        ChatTimelineMessage(
          message: ChatMessage(
            id: id,
            channelId: 1,
            authorId: 7 + id % 2,
            keyVersion: 1,
            ciphertext: null,
            createdAt: DateTime.utc(2026, 9, 25, 10, id),
          ),
          state: ChatMessageState.ready,
          text: isVoice ? null : 'hello',
          attachments: [
            if (isVoice)
              ChatOpenAttachment(
                id: 'v$id',
                name: 'Voice message.m4a',
                mime: 'audio/mp4',
                size: 3,
                key: Uint8List(32),
                nonce: Uint8List(16),
                voice: const ChatVoiceItem(duration: Duration(minutes: 2)),
              ),
          ],
        );

    final m4a = File(
      'test/testdata/voice_messages/plain.m4a',
    ).readAsBytesSync();
    final wav = File(
      'test/testdata/voice_messages/firefox.wav',
    ).readAsBytesSync();

    /// The page with voice messages 20, 21 and 23, the range from 20 picked.
    Future<(GoRouter, FakeChat, List<String>)> pumpRange(
      WidgetTester tester, {
      Size size = wide,
      Completer<void>? stall,
    }) async {
      final chat = FakeChat();
      chat.entries[1] = [
        message(20),
        message(21),
        message(22, isVoice: false),
        message(23),
      ];
      final saved = <String>[];
      final (router, _) = await pumpChat(
        tester,
        size: size,
        chat: chat,
        voiceRange: ChatVoiceRangeController(
          saveFile: ({required plaintext, required fileName}) async {
            await plaintext.drain<void>();
            await stall?.future;
            saved.add(fileName);
            return fileName;
          },
        ),
      );
      chat.opened[1]!.files.addAll({'v20': m4a, 'v21': wav, 'v23': m4a});
      await tester.tap(key('message_menu_20'));
      await tester.pumpAndSettle();
      await tester.tap(key('message_save_voices_20'));
      await tester.pumpAndSettle();
      return (router, chat, saved);
    }

    const desktop = TargetPlatformVariant({TargetPlatform.macOS});

    for (final (name, size) in [('narrow', narrow), ('wide', wide)]) {
      testWidgets('picks to the latest, then to the one tapped, $name', (
        tester,
      ) async {
        final (_, _, saved) = await pumpRange(tester, size: size);
        expect(find.text('3 voice messages, 6 min'), findsOneWidget);
        await tester.ensureVisible(key('voice_message_pick_v21'));
        await tester.tap(key('voice_message_pick_v21'));
        await tester.pumpAndSettle();
        expect(find.text('2 voice messages, 4 min'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Leaving the WAV's download early ends outside the fake clock.
        await tester.runAsync(() async {
          await tester.tap(key('voice_range_device'));
          for (var i = 0; i < 100 && saved.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        await tester.pumpAndSettle();
        expect(saved, ['Voice messages 2026-09-25.m4a']);
        expect(
          find.text(
            'Saved 1 of 2. 1 was recorded in another format. '
            'Save it from its own menu.',
          ),
          findsOneWidget,
        );
        expect(key('voice_range'), findsNothing);
        expect(key('voice_message_pick_v21'), findsNothing);
      }, variant: desktop);
    }

    testWidgets('Cancel lets go of it', (tester) async {
      final (_, _, saved) = await pumpRange(tester);
      await tester.tap(key('voice_range_cancel'));
      await tester.pumpAndSettle();
      expect(key('voice_range'), findsNothing);
      expect(saved, isEmpty);
    }, variant: desktop);

    testWidgets('opening another channel closes it, saving or not', (
      tester,
    ) async {
      final stall = Completer<void>();
      final (router, _, _) = await pumpRange(tester, stall: stall);
      await tester.tap(key('voice_range_device'));
      await tester.pump();
      await tester.pump();
      expect(key('voice_range_progress'), findsOneWidget);
      router.go('/chat/2');
      await tester.pumpAndSettle();
      expect(key('voice_range'), findsNothing);
      stall.complete();
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsNothing);
    }, variant: desktop);
  });
}
