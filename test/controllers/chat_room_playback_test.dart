import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_room_playback.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/read_aloud_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/video_session.dart';
import 'package:quark/services/read_aloud_engine.dart';
import 'package:quark/services/slideshow_music_player.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_chat_rooms.dart';
import '../support/fake_media_session.dart';
import '../support/fake_music_engine.dart';
import '../support/fake_picture_in_picture.dart';
import '../support/fake_read_aloud.dart';
import '../support/fake_video_player_platform.dart';

/// #5943: joining a voice room pauses every kind of sound, once.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVideoPlayerPlatform platform;
  late FakeChatRooms rooms;
  late FakeMusicEngine musicEngine;
  late MusicPlayerController music;
  late FakeMusicEngine voiceEngine;
  late ChatVoicePlayerController voice;
  late VideoWindowController video;

  setUp(() {
    final original = VideoPlayerPlatform.instance;
    addTearDown(() => VideoPlayerPlatform.instance = original);
    platform = VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
      duration: const Duration(minutes: 1),
    );
    rooms = FakeChatRooms();
    musicEngine = FakeMusicEngine();
    music = MusicPlayerController(
      queue: PlayQueueController(owner: () => 'ann'),
      engine: () => musicEngine,
      mediaSession: FakeMediaSession(),
      canAutoplay: () => true,
      gainOf: (_) async => null,
    );
    addTearDown(music.dispose);
    voiceEngine = FakeMusicEngine();
    voice = ChatVoicePlayerController(
      newEngine: () => voiceEngine,
      music: music,
      mediaSession: FakeMediaSession(),
      accountChanges: ChangeNotifier(),
      chatLocked: () => false,
      openTrack: (_) => const Stream.empty(),
      openMedia:
          ({
            required String name,
            required String mime,
            required Stream<List<int>> plaintext,
          }) async => (uri: Uri.parse('mem:$name'), release: () async {}),
    );
    addTearDown(voice.dispose);
    video = VideoWindowController(
      music: music,
      voice: voice,
      accountChanges: ChangeNotifier(),
      chatLocked: () => false,
      pictureInPicture: FakePictureInPicture(),
    );
    addTearDown(video.dispose);
    pausePlaybackOnJoin(rooms, music: music, voice: voice, video: video);
  });

  Future<void> go(ChatRoomPhase phase) async {
    rooms.change(() => rooms.phase = phase);
    await pumpEventQueue();
  }

  /// Joins and leaves a room with one kind of sound playing, starts it again
  /// inside, and drops and gets back in.
  Future<void> follow({
    required Future<void> Function() start,
    required bool Function() isPlaying,
  }) async {
    await start();
    await pumpEventQueue();
    expect(isPlaying(), isTrue, reason: 'before joining');

    await go(ChatRoomPhase.joining);
    expect(isPlaying(), isFalse, reason: 'joining');
    await go(ChatRoomPhase.inside);
    await go(ChatRoomPhase.out);
    expect(isPlaying(), isFalse, reason: 'after leaving');

    await go(ChatRoomPhase.joining);
    await go(ChatRoomPhase.inside);
    await start();
    await pumpEventQueue();
    expect(isPlaying(), isTrue, reason: 'started inside');
    // Someone else coming, going or talking says the same phase again.
    await go(ChatRoomPhase.inside);
    await go(ChatRoomPhase.reconnecting);
    await go(ChatRoomPhase.inside);
    expect(isPlaying(), isTrue, reason: 'after a reconnect');

    await go(ChatRoomPhase.out);
    expect(isPlaying(), isTrue, reason: 'leaving stops nothing');
  }

  const song = MusicTrack(relPath: 'one.mp3', title: 'One');

  Future<void> playSong() async {
    if (music.track != null) return music.play();
    music.queue.playOne(song);
    music.playQueueCurrent();
  }

  ChatVoiceTrack message(String id) => ChatVoiceTrack(
    channelId: 1,
    messageId: 7,
    author: 'ada',
    file: ChatOpenAttachment(
      id: id,
      name: id,
      mime: 'audio/mp4',
      size: 3,
      key: Uint8List(32),
      nonce: Uint8List(16),
      voice: const ChatVoiceItem(duration: Duration(seconds: 10)),
    ),
  );
  Future<void> playMessage() async =>
      expect(await voice.play('v', () async => [message('v')]), isNull);

  Future<VideoSession> openVideo() async {
    final player = VideoPlayerController.networkUrl(Uri.parse('mem:video'));
    await player.initialize();
    final session = VideoSession(id: 'video', name: 'video', player: player);
    video.own(session);
    addTearDown(() => video.close(session));
    return session;
  }

  test(
    'music',
    () => follow(start: playSong, isPlaying: () => music.isPlaying),
  );

  test('a track still loading stays paused', () async {
    unawaited(playSong());
    expect(music.loading, isTrue);
    await go(ChatRoomPhase.joining);
    expect(music.loading, isFalse);
    expect(music.isPlaying, isFalse);
    music.play();
    await pumpEventQueue();
    expect(music.isPlaying, isTrue);
  });

  test('a voice message', () {
    return follow(start: playMessage, isPlaying: () => voice.playing);
  });

  test(
    'music a voice message had paused does not come back after it',
    () async {
      await playSong();
      await pumpEventQueue();
      await playMessage();
      expect(music.isPlaying, isFalse);
      await go(ChatRoomPhase.joining);
      await playMessage();
      expect(voice.playing, isTrue);
      voiceEngine.complete();
      await pumpEventQueue();
      expect(voice.track, isNull);
      expect(music.isPlaying, isFalse);
    },
  );

  test('a video on its page', () async {
    final session = await openVideo();
    await follow(
      start: session.player.play,
      isPlaying: () => session.player.value.isPlaying,
    );
  });

  test('a video in the floating window', () async {
    final session = await openVideo();
    await session.player.play();
    // The window plays on through a pause that comes with its moving.
    video.shrink(session);
    await go(ChatRoomPhase.joining);
    expect(session.player.value.isPlaying, isFalse);
    expect(video.windowed, session);
    await go(ChatRoomPhase.out);
    await follow(
      start: session.player.play,
      isPlaying: () => session.player.value.isPlaying,
    );
  });

  test('Read Aloud', () async {
    final readAloud = ReadAloudController(
      chapterCount: () => 1,
      blocksOf: (_) => [
        const QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'One. Two.')],
        ),
      ],
      chapterError: (_) => null,
      bookLanguage: () => 'en',
      currentStartLocator: () => const BookLocator(chapter: 0),
      onRequestChapter: (_) {},
      onFollowLocator: (_) {},
      onSaveLocator: (_, {flushNow = false}) {},
      createEngine: () => FakeReadAloudEngine(
        voices: const [ReadAloudVoice(id: 'en', name: 'En', locale: 'en-US')],
      ),
      createAudioSession: FakeReadAloudAudioSession.new,
      rooms: rooms,
      pauseMusic: () {},
      musicPlaybackListenable: ChangeNotifier(),
      isMusicPlaying: () => false,
      loadSpeed: () => 1,
      saveSpeed: (_) async {},
      loadVoiceId: (_) => null,
      saveVoiceId: (_, _) async {},
      deviceLocale: () => 'en-US',
      isWeb: false,
      sentencePauseScaleFloor: Duration.zero,
    );
    await follow(
      start: readAloud.togglePlayPause,
      isPlaying: () => readAloud.isPlaying,
    );
    readAloud.dispose();
    // It has let go of the rooms.
    await go(ChatRoomPhase.joining);
  });

  test('the music behind a slideshow', () async {
    final slideshow = VideoPlayerSlideshowMusic(rooms: rooms);
    addTearDown(slideshow.stop);
    await slideshow.play([Uri.parse('mem:a')]);
    await follow(start: slideshow.resume, isPlaying: () => platform.playing);
    await slideshow.stop();
    await go(ChatRoomPhase.joining);
  });
}
