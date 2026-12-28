import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/chat_voice_recorder_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/pages/chat_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';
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
    ChatVoicePlayerController? player,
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
            ),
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
}
