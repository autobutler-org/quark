import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/services/decrypted_media.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_music_engine.dart';

/// Playing voice messages in the thread (#5837).
void main() {
  late FakeMusicEngine engine;
  late List<String> released;
  late ChatVoicePlayerController player;
  Completer<void>? opening;

  ChatAttachmentItem item(String id) => ChatAttachmentItem(
    id: id,
    name: '$id.m4a',
    mime: 'audio/mp4',
    size: 3,
    kind: ChatAttachmentKind.voice,
    voice: const ChatVoiceItem(duration: Duration(seconds: 10)),
  );

  Stream<List<int>> bytes() => Stream.value([1, 2, 3]);

  setUp(() {
    engine = FakeMusicEngine();
    released = [];
    opening = null;
    final music = MusicPlayerController();
    player = ChatVoicePlayerController(
      newEngine: () => engine,
      music: music,
      openMedia:
          ({
            required String name,
            required String mime,
            required Stream<List<int>> plaintext,
          }) async {
            await plaintext.drain<void>();
            await opening?.future;
            return (
              uri: Uri.parse('mem:$name'),
              release: () async => released.add(name),
            );
          },
    );
    addTearDown(() {
      player.dispose();
      music.dispose();
    });
  });

  test('decrypts once, then plays and pauses', () async {
    opening = Completer();
    final started = player.toggle(item('a'), bytes);
    await pumpEventQueue();
    expect(player.isLoading('a'), isTrue);
    opening!.complete();
    expect(await started, isNull);
    expect(player.isPlaying('a'), isTrue);

    await player.toggle(item('a'), bytes);
    expect(player.isPlaying('a'), isFalse);
    await player.toggle(item('a'), bytes);
    expect(player.isPlaying('a'), isTrue);
    expect(engine.loads, [Uri.parse('mem:a.m4a')]);
  });

  test('another message takes over, and each keeps its place', () async {
    await player.toggle(item('a'), bytes);
    engine.position = const Duration(seconds: 4);
    await player.toggle(item('b'), bytes);

    expect(released, ['a.m4a']);
    expect(player.isPlaying('a'), isFalse);
    expect(player.isPlaying('b'), isTrue);
    expect(player.positionOf('a'), const Duration(seconds: 4));

    await player.toggle(item('a'), bytes);
    expect(engine.seeks, [const Duration(seconds: 4)]);
  });

  test('one picked while another loads wins', () async {
    opening = Completer();
    final first = player.toggle(item('a'), bytes);
    await pumpEventQueue();
    final second = player.toggle(item('b'), bytes);
    await pumpEventQueue();
    opening!.complete();
    await Future.wait([first, second]);

    expect(released, ['a.m4a']);
    expect(player.isPlaying('b'), isTrue);
    expect(engine.loads, [Uri.parse('mem:b.m4a')]);
  });

  test('a seek before playing is where it starts', () async {
    player.seek('a', const Duration(seconds: 7));
    expect(player.positionOf('a'), const Duration(seconds: 7));
    await player.toggle(item('a'), bytes);
    expect(player.positionOf('a'), const Duration(seconds: 7));
  });

  test('one played to its end is back at the start', () async {
    await player.toggle(item('a'), bytes);
    engine.complete();
    expect(player.isPlaying('a'), isFalse);
    expect(player.positionOf('a'), Duration.zero);
  });

  test('a message that will not open is an error, and can be tried '
      'again', () async {
    final error = await player.toggle(
      item('a'),
      () => Stream.error(StateError('gone')),
    );
    expect(error, isStateError);
    expect(player.isLoading('a'), isFalse);
    expect(await player.toggle(item('a'), bytes), isNull);
    expect(player.isPlaying('a'), isTrue);
  });

  test('stop lets go and forgets every place', () async {
    await player.toggle(item('a'), bytes);
    engine.position = const Duration(seconds: 4);
    await player.stop();
    expect(released, ['a.m4a']);
    expect(player.positionOf('a'), Duration.zero);
  });

  test(
    'a decrypted file is where a player can open it until released',
    () async {
      final media = await openDecryptedMedia(
        name: '../odd name.m4a',
        mime: 'audio/mp4',
        plaintext: bytes(),
      );
      expect(media.uri.scheme, 'file');
      expect(media.uri.path, isNot(contains('/../')));
      await media.release();
    },
  );
}
