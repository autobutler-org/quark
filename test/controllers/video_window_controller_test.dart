import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/controllers/video_playback_controller.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/video_session.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/picture_in_picture.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_media_session.dart';
import '../support/fake_music_engine.dart';
import '../support/fake_picture_in_picture.dart';
import '../support/fake_video_player_platform.dart';
import '../support/secure_storage.dart';

/// #5840: one of the video, music and a voice message plays at a time, and
/// the window goes with the account.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const song = MusicTrack(relPath: 'one.mp3', title: 'One');
  late VideoPlayerPlatform original;
  late PlayQueueController queue;
  late MusicPlayerController music;
  late ChatVoicePlayerController voice;
  late ValueNotifier<int> account;
  late bool locked;
  late VideoWindowController owner;
  late FakePictureInPicture system;
  late FakeVideoPlayerPlatform platform;
  late List<Duration> saved;
  late List<String> released;

  setUp(() {
    original = VideoPlayerPlatform.instance;
    system = FakePictureInPicture();
    platform = VideoPlayerPlatform.instance = FakeVideoPlayerPlatform(
      duration: const Duration(minutes: 1),
    );
    queue = PlayQueueController(owner: () => 'ann');
    music = MusicPlayerController(
      queue: queue,
      engine: FakeMusicEngine.new,
      mediaSession: FakeMediaSession(),
    );
    voice = ChatVoicePlayerController(
      newEngine: FakeMusicEngine.new,
      music: music,
      mediaSession: FakeMediaSession(),
      openTrack: (_) => const Stream.empty(),
      openMedia:
          ({
            required String name,
            required String mime,
            required Stream<List<int>> plaintext,
          }) async => (uri: Uri.parse('mem:$name'), release: () async {}),
    );
    account = ValueNotifier(0);
    locked = false;
    owner = VideoWindowController(
      music: music,
      voice: voice,
      accountChanges: account,
      chatLocked: () => locked,
      pictureInPicture: system,
    );
    saved = [];
    released = [];
  });
  tearDown(() {
    owner.dispose();
    voice.dispose();
    music.dispose();
    VideoPlayerPlatform.instance = original;
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  Future<VideoSession> open(String id, {bool isChat = false}) async {
    final player = VideoPlayerController.networkUrl(
      Uri.parse('mem:$id'),
      videoPlayerOptions: pictureInPictureOptions,
    );
    await player.initialize();
    final session = VideoSession(
      id: id,
      name: id,
      player: player,
      isChat: isChat,
      playback: VideoPlaybackController(
        relPath: id,
        save: (_, {serial, required position, required duration}) async {
          saved.add(position);
          return PlaybackPosition(position: position);
        },
      ),
      release: () async => released.add(id),
    )..startSavingPlace();
    owner.own(session);
    await player.play();
    await settle();
    return session;
  }

  Future<void> playMusic() async {
    queue.playFrom([song], song);
    await settle();
    music.play();
    await settle();
    expect(music.isPlaying, isTrue);
  }

  Future<void> playVoice() async {
    await voice.play(
      'a',
      () async => [
        ChatVoiceTrack(
          channelId: 1,
          messageId: 1,
          author: 'ada',
          file: ChatOpenAttachment(
            id: 'a',
            name: 'a',
            mime: 'audio/mp4',
            size: 0,
            key: Uint8List(32),
            nonce: Uint8List(16),
          ),
        ),
      ],
    );
    await settle();
    expect(voice.playing, isTrue);
  }

  for (final small in [false, true]) {
    final where = small ? 'in the window' : 'on its page';
    test(
      'only one of a video $where, music and a voice message plays',
      () async {
        await playMusic();
        final video = await open('a');
        if (small) owner.shrink(video);
        final player = video.player;
        expect(player.value.isPlaying, isTrue);
        expect(music.isPlaying, isFalse);

        await playMusic();
        expect(player.value.isPlaying, isFalse);

        await player.play();
        await settle();
        expect(music.isPlaying, isFalse);

        await playVoice();
        expect(player.value.isPlaying, isFalse);

        await player.play();
        await settle();
        expect(voice.playing, isFalse);
        expect(player.value.isPlaying, isTrue);
        await owner.close(video);
      },
    );
  }

  test('a video plays again after another was opened over it', () async {
    final under = await open('a');
    final over = await open('b');
    expect(under.player.value.isPlaying, isFalse);
    await owner.close(over);
    owner.own(under);
    await under.player.play();
    await playMusic();
    expect(under.player.value.isPlaying, isFalse);
    await owner.close(under);
    expect(released, ['b', 'a']);
  });

  test('another account closes the window without saving to it', () async {
    SharedPreferences.setMockInitialValues({});
    mockSecureStorage();
    await AppSettings.instance.load();
    final video = await open('a');
    owner.shrink(video);
    account.value++;
    expect(owner.windowed, same(video));

    saved.clear();
    await AppSettings.instance.addHost(
      HostEntry(name: 'other', hostAddress: 'https://other.local'),
    );
    account.value++;
    await settle();
    expect(owner.windowed, isNull);
    expect(released, ['a']);
    expect(saved, isEmpty);
  });

  test('chat locking closes the window on a chat video only', () async {
    owner.shrink(await open('file'));
    locked = true;
    account.value++;
    expect(owner.windowed?.id, 'file');

    owner.shrink(await open('chat', isChat: true));
    account.value++;
    await settle();
    expect(owner.windowed, isNull);
    expect(released, ['file', 'chat']);
  });

  test('claiming another video closes the one in the window', () async {
    final video = await open('a');
    owner.shrink(video);
    expect(owner.claim('b'), isNull);
    expect(owner.windowed, isNull);
    await settle();
    expect(released, ['a']);
  });

  /// #5841: the system's own window, faked.
  group('picture-in-picture', () {
    void lifecycle(List<AppLifecycleState> states) => states.forEach(
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged,
    );
    void hide() => lifecycle([
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    void show() => lifecycle([
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);

    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('goes out and back, still playing', () async {
      final video = await open('a');
      expect(owner.canPopOut(video.player), isTrue);
      expect(await owner.togglePoppedOut(), isTrue);
      expect(owner.poppedOut, same(video));
      platform.position = const Duration(seconds: 20);

      await owner.togglePoppedOut();
      await settle();
      expect(owner.poppedOut, isNull);
      expect(video.player.value.isPlaying, isTrue);
      expect(platform.seeks, isEmpty);
      expect(saved.last, const Duration(seconds: 20));
      await owner.close(video);
    });

    test('closing the window pauses and saves the place', () async {
      final video = await open('a');
      await owner.togglePoppedOut();
      platform.position = const Duration(seconds: 42);
      system.change(false, closed: true);
      await settle();
      await settle();
      expect(video.player.value.isPlaying, isFalse);
      expect(video.player.value.position, const Duration(seconds: 42));
      expect(saved.last, const Duration(seconds: 42));
      await owner.close(video);
    });

    test('is not offered without a system window', () async {
      system.supported = false;
      final video = await open('a');
      expect(owner.canPopOut(video.player), isFalse);
      expect(system.armed, isNull);
      await owner.close(video);
    });

    test('a refusal leaves the video where it is', () async {
      system.refuses = true;
      final video = await open('a');
      expect(await owner.togglePoppedOut(), isFalse);
      expect(owner.poppedOut, isNull);
      expect(video.player.value.isPlaying, isTrue);
      await owner.close(video);
    });

    test('is ready to open by itself only while a video plays', () async {
      final video = await open('a');
      expect(system.armed, same(video.player));
      await video.player.pause();
      expect(system.armed, isNull);
      await video.player.play();
      expect(system.armed, same(video.player));
      await owner.close(video);
      expect(system.armed, isNull);
    });

    test('goes with its video', () async {
      final video = await open('a');
      await owner.togglePoppedOut();
      await owner.close(video);
      expect(system.isOpen, isFalse);
      expect(owner.poppedOut, isNull);
    });

    test('Android pauses a hidden video and plays it on after', () async {
      final video = await open('a');
      hide();
      expect(video.player.value.isPlaying, isFalse);
      show();
      expect(video.player.value.isPlaying, isTrue);
      await owner.close(video);
    });

    test("closing Android's window leaves the video paused", () async {
      system.shrinksApp = true;
      final video = await open('a');
      lifecycle([AppLifecycleState.inactive]);
      system.change(true);
      expect(video.player.value.isPlaying, isTrue);
      lifecycle([AppLifecycleState.hidden, AppLifecycleState.paused]);
      system.change(false, closed: true);
      await settle();
      show();
      expect(video.player.value.isPlaying, isFalse);
      await owner.close(video);
    });

    test(
      "closing Android's window before pause settles does not auto-resume (#6040)",
      () async {
        system.shrinksApp = true;
        final video = await open('a');
        lifecycle([AppLifecycleState.inactive]);
        system.change(true);
        expect(video.player.value.isPlaying, isTrue);

        // PiP closes while platform pause() is still in flight and lifecycle
        // events arrive before pause() settles.
        final pauseGate = platform.pauseGate = Completer<void>();
        system.change(false, closed: true);
        platform.playingByPlatform();
        await settle();
        lifecycle([
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        pauseGate.complete();
        platform.pauseGate = null;
        await settle();
        await settle();

        show();
        await settle();
        expect(video.player.value.isPlaying, isFalse);
        await owner.close(video);
      },
    );

    test('an iPhone keeps playing only in its window', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final video = await open('a');
      hide();
      system.change(true);
      await Future<void>.delayed(
        VideoWindowController.popOutTime + const Duration(milliseconds: 50),
      );
      expect(video.player.value.isPlaying, isTrue);
      show();
      system.change(false);
      await settle();
      expect(video.player.value.isPlaying, isTrue);

      hide();
      await Future<void>.delayed(
        VideoWindowController.popOutTime + const Duration(milliseconds: 50),
      );
      expect(video.player.value.isPlaying, isFalse);
      show();
      expect(video.player.value.isPlaying, isTrue);
      await owner.close(video);
    });
  });
}
