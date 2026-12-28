import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/decrypted_media.dart';
import 'package:quark/services/media_session_coordinator.dart';
import 'package:quark/services/now_playing_reporter.dart';
import 'package:quark/services/play_history_reporter.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_media_session.dart';
import '../support/fake_music_engine.dart';
import '../support/secure_storage.dart';

/// Playing voice messages (#5837), one after another and past the channel they
/// are in (#5838).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeMusicEngine engine;
  late FakeMusicEngine musicEngine;
  late FakeMediaSession system;
  late MusicPlayerController music;
  late ChatVoicePlayerController player;
  late ChangeNotifier account;
  late bool locked;

  /// The ids whose decrypted copy is there now, and all ever made.
  late Set<String> decrypted;
  late List<String> opened;
  late List<String> released;
  late Set<String> broken;

  /// Holds back the decrypting of a message, by id.
  late Map<String, Completer<void>> gates;

  ChatVoiceTrack track(String id) => ChatVoiceTrack(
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

  Future<Object?> play(String ids) => player.play(
    ids[0],
    () async => [for (final id in ids.split('')) track(id)],
  );

  Uri uri(String id) => Uri.parse('mem:$id');

  setUp(() async {
    mockSecureStorage();
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    engine = FakeMusicEngine();
    musicEngine = FakeMusicEngine();
    system = FakeMediaSession();
    account = ChangeNotifier();
    locked = false;
    decrypted = {};
    opened = [];
    released = [];
    broken = {};
    gates = {};
    final coordinator = MediaSessionCoordinator(system);
    music = MusicPlayerController(
      queue: PlayQueueController(owner: () => 'ann'),
      engine: () => musicEngine,
      mediaSession: coordinator.join(),
      mediaUrl: (path, {serial}) => Uri.http('quark.test', path),
      canAutoplay: () => true,
      gainOf: (_) async => null,
      playHistoryReporter: (serial, relPath) => PlayHistoryReporter(
        serial: serial,
        relPath: relPath,
        record: ({required serial, required relPath}) async {},
      ),
      nowPlayingReporter: (serial, relPath) => NowPlayingReporter(
        serial: serial,
        relPath: relPath,
        report:
            ({
              required serial,
              required relPath,
              required positionMs,
              required durationMs,
              required paused,
            }) async {},
        clear: () async {},
      ),
    );
    player = ChatVoicePlayerController(
      newEngine: () => engine,
      music: music,
      mediaSession: coordinator.join(),
      accountChanges: account,
      chatLocked: () => locked,
      openTrack: (track) => broken.contains(track.file.id)
          ? Stream.error(StateError('gone'))
          : Stream.value([1, 2, 3]),
      openMedia:
          ({
            required String name,
            required String mime,
            required Stream<List<int>> plaintext,
          }) async {
            opened.add(name);
            await gates[name]?.future;
            await plaintext.drain<void>();
            decrypted.add(name);
            return (
              uri: uri(name),
              release: () async {
                decrypted.remove(name);
                released.add(name);
              },
            );
          },
    );
    addTearDown(() {
      player.dispose();
      music.dispose();
    });
  });

  Future<void> playMusic() async {
    const song = MusicTrack(relPath: 'song.mp3', title: 'Song');
    music.queue.playFrom([song], song);
    music.play();
    await pumpEventQueue();
    expect(music.isPlaying, isTrue);
  }

  test('decrypts once, then plays and pauses', () async {
    final gate = gates['a'] = Completer();
    final started = play('a');
    await pumpEventQueue();
    expect(player.isLoading('a'), isTrue);
    gate.complete();
    expect(await started, isNull);
    expect(player.isPlaying('a'), isTrue);

    await play('a');
    expect(player.isPlaying('a'), isFalse);
    await play('a');
    expect(player.isPlaying('a'), isTrue);
    expect(engine.loads, [uri('a')]);
  });

  test('another message takes over, and each keeps its place', () async {
    await play('a');
    engine.position = const Duration(seconds: 4);
    await play('b');

    expect(released, ['a']);
    expect(player.isPlaying('a'), isFalse);
    expect(player.isPlaying('b'), isTrue);
    expect(player.positionOf('a'), const Duration(seconds: 4));

    await play('a');
    expect(engine.seeks, [const Duration(seconds: 4)]);
  });

  test('one picked while another loads wins', () async {
    final gate = gates['a'] = Completer();
    final first = play('a');
    await pumpEventQueue();
    final second = play('b');
    await pumpEventQueue();
    gate.complete();
    await Future.wait([first, second]);
    await pumpEventQueue();

    expect(decrypted, {'b'});
    expect(player.isPlaying('b'), isTrue);
    expect(engine.loads, [uri('b')]);
  });

  test('a seek before playing is where it starts', () async {
    player.seek('a', const Duration(seconds: 7));
    expect(player.positionOf('a'), const Duration(seconds: 7));
    await play('a');
    expect(player.positionOf('a'), const Duration(seconds: 7));
  });

  test('the last one played to its end puts everything away', () async {
    await play('a');
    expect(player.track, isNotNull);
    engine.complete();
    await pumpEventQueue();
    expect(player.isPlaying('a'), isFalse);
    expect(player.positionOf('a'), Duration.zero);
    expect(player.track, isNull);
    expect(decrypted, isEmpty);
    expect(system.cleared, isTrue);
  });

  test('a message pressed that will not open is an error, and can be tried '
      'again', () async {
    broken = {'a'};
    expect(await play('ab'), isStateError);
    expect(player.isLoading('a'), isFalse);
    expect(player.track, isNull);
    broken = {};
    expect(await play('ab'), isNull);
    expect(player.isPlaying('a'), isTrue);
  });

  test('stop lets go and forgets every place', () async {
    await play('a');
    engine.position = const Duration(seconds: 4);
    await player.stop();
    expect(released, ['a']);
    expect(player.positionOf('a'), Duration.zero);
  });

  test('plays a run in order, the next one decrypted ahead', () async {
    await play('abc');
    await pumpEventQueue();
    expect(decrypted, {'a', 'b'});
    expect(engine.next, uri('b'));

    engine.advance();
    await pumpEventQueue();
    expect(player.isPlaying('b'), isTrue);
    expect(decrypted, {'b', 'c'});

    engine.advance();
    await pumpEventQueue();
    expect(player.isPlaying('c'), isTrue);
    expect(player.hasNext, isFalse);
    expect(engine.loads, [uri('a')]);
    expect(opened, ['a', 'b', 'c']);
  });

  test('one that ends while the next is decrypting waits for that '
      'copy', () async {
    final gate = gates['b'] = Completer<void>();
    await play('ab');
    await pumpEventQueue();
    engine.complete();
    await pumpEventQueue();
    expect(player.isLoading('b'), isTrue);
    gate.complete();
    await pumpEventQueue();
    expect(player.isPlaying('b'), isTrue);
    expect(opened, ['a', 'b']);
  });

  test('one that will not open is skipped, and the notice says so', () async {
    broken = {'b', 'c'};
    await play('abcde');
    await pumpEventQueue();
    expect(player.notice, isNull);
    engine.complete();
    await pumpEventQueue();
    expect(player.isPlaying('d'), isTrue);
    expect(player.notice, Errors.voiceMessagesSkipped(2));

    engine.advance();
    await pumpEventQueue();
    expect(player.isPlaying('e'), isTrue);
    expect(player.notice, isNull);
  });

  test('a next one that failed early is tried again at its turn', () async {
    broken = {'b'};
    await play('ab');
    await pumpEventQueue();
    broken = {};
    engine.complete();
    await pumpEventQueue();
    expect(player.isPlaying('b'), isTrue);
    expect(player.notice, isNull);
  });

  testWidgets('with only broken ones left it says so, then ends', (
    tester,
  ) async {
    broken = {'b'};
    await play('ab');
    await tester.pump();
    engine.complete();
    await tester.pump();
    await tester.pump();
    expect(player.track, isNotNull);
    expect(player.loading, isFalse);
    expect(player.notice, Errors.voiceMessagesSkipped(1));

    await tester.pump(ChatVoicePlayerController.noticeTime);
    await tester.pump();
    expect(player.track, isNull);
  });

  test('next moves on, and does nothing at the last', () async {
    await play('ab');
    await pumpEventQueue();
    player.next();
    await pumpEventQueue();
    expect(player.isPlaying('b'), isTrue);
    expect(decrypted, {'b'});
    player.next();
    await pumpEventQueue();
    expect(player.isPlaying('b'), isTrue);
  });

  test('a pause while the next one loads keeps it from starting', () async {
    broken = {'b'};
    await play('ab');
    await pumpEventQueue();
    broken = {};
    final gate = gates['b'] = Completer();
    engine.complete();
    await pumpEventQueue();
    expect(player.loading, isTrue);
    player.pause();
    gate.complete();
    await pumpEventQueue();
    expect(player.loading, isFalse);
    expect(player.playing, isFalse);
  });

  test('the speed goes round, holds from one message to the next, and is '
      'remembered', () async {
    await play('ab');
    await pumpEventQueue();
    player.cycleSpeed();
    expect((player.speed, engine.speeds.last), (1.5, 1.5));
    engine.speeds.clear();
    engine.advance();
    await pumpEventQueue();
    expect(engine.speeds, [1.5]);

    await AppSettings.instance.load();
    expect(player.speed, 1.5);
    player.cycleSpeed();
    expect(player.speed, 2);
    player.cycleSpeed();
    expect(player.speed, 1);
  });

  test('the system media controls work it, and say only that it is a voice '
      'message', () async {
    await playMusic();
    await play('ab');
    await pumpEventQueue();
    expect(system.item!.title, 'Voice message');
    expect((system.item!.artist, system.item!.album), ('', ''));
    expect(system.playing, isTrue);

    system.actions!.pause();
    await pumpEventQueue();
    expect(player.playing, isFalse);
    expect(system.playing, isFalse);
    system.actions!.play();
    await pumpEventQueue();
    expect(player.isPlaying('a'), isTrue);
    system.actions!.seekForward();
    expect(player.positionOf('a'), const Duration(seconds: 10));
    system.actions!.previous();
    expect(player.positionOf('a'), Duration.zero);
    system.actions!.next();
    await pumpEventQueue();
    expect(player.isPlaying('b'), isTrue);

    engine.complete();
    await pumpEventQueue();
    expect(system.item!.title, 'Song');
  });

  test('music pauses for a run and picks up after it', () async {
    await playMusic();
    await play('ab');
    await pumpEventQueue();
    expect(music.isPlaying, isFalse);
    engine.advance();
    await pumpEventQueue();
    expect(music.isPlaying, isFalse);
    engine.complete();
    await pumpEventQueue();
    expect(music.isPlaying, isTrue);
    expect(musicEngine.loads, hasLength(1));
  });

  test('music that was not playing stays that way', () async {
    await playMusic();
    music.pause();
    await play('a');
    engine.complete();
    await pumpEventQueue();
    expect(music.isPlaying, isFalse);
  });

  test('closing leaves music paused, and the message its place', () async {
    await playMusic();
    await play('a');
    engine.position = const Duration(seconds: 4);
    await player.close();
    await pumpEventQueue();
    expect(music.isPlaying, isFalse);
    expect(player.track, isNull);
    expect(player.positionOf('a'), const Duration(seconds: 4));
  });

  test('music or a video starting pauses the message', () async {
    await playMusic();
    await play('a');
    music.play();
    await pumpEventQueue();
    expect(music.isPlaying, isTrue);
    expect(player.playing, isFalse);

    music.pause();
    await player.togglePlay();
    final video = ValueNotifier(false);
    addTearDown(video.dispose);
    player.yieldTo(video, () => video.value);
    expect(player.playing, isTrue);
    video.value = true;
    expect(player.playing, isFalse);
  });

  for (final (name, change) in <(String, Future<void> Function())>[
    ('chat locking', () async => locked = true),
    (
      'switching to another Quark',
      () => AppSettings.instance.addHost(
        HostEntry(name: 'other', hostAddress: 'https://other.local'),
      ),
    ),
  ]) {
    test('$name stops it and leaves nothing decrypted', () async {
      await playMusic();
      final gate = gates['c'] = Completer<void>();
      await play('abc');
      await pumpEventQueue();
      engine.advance();
      await pumpEventQueue();
      expect(decrypted, {'b'});
      expect(opened, ['a', 'b', 'c']);

      await change();
      account.notifyListeners();
      gate.complete();
      await pumpEventQueue();
      expect(player.track, isNull);
      expect(engine.value.playing, isFalse);
      expect(music.isPlaying, isFalse);
      expect(decrypted, isEmpty);
    });
  }

  test('a copy no longer wanted is not written out', () async {
    final before = _leftovers();
    final chunks = StreamController<List<int>>();
    final player = ChatVoicePlayerController(
      newEngine: () => FakeMusicEngine(),
      music: music,
      mediaSession: FakeMediaSession(),
      accountChanges: account,
      chatLocked: () => locked,
      openTrack: (_) => chunks.stream,
    );
    addTearDown(player.dispose);
    final started = player.play('a', () async => [track('a')]);
    chunks.add([1]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(_leftovers().difference(before), hasLength(1));

    locked = true;
    account.notifyListeners();
    chunks.add([2]);
    await started;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(_leftovers().difference(before), isEmpty);
    unawaited(chunks.close());
  });

  test(
    'a decrypted file is where a player can open it until released',
    () async {
      final media = await openDecryptedMedia(
        name: '../odd name.m4a',
        mime: 'audio/mp4',
        plaintext: Stream.value([1, 2, 3]),
      );
      expect(media.uri.scheme, 'file');
      expect(media.uri.path, isNot(contains('/../')));
      await media.release();
      expect(File.fromUri(media.uri).existsSync(), isFalse);
    },
  );
}

/// The folders decrypted chat media is in right now.
Set<String> _leftovers() => {
  for (final entry in Directory.systemTemp.listSync())
    if (entry.path.contains('quark-chat-')) entry.path,
};
