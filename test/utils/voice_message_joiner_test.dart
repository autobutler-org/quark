import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/voice_message_joiner.dart';

import '../support/mp4_frames.dart';

/// Joining voice messages into one file (#5839). The clips are described in
/// `test/testdata/voice_messages/README.md`.
void main() {
  Uint8List clip(String name) =>
      File('test/testdata/voice_messages/$name').readAsBytesSync();

  /// [bytes] as a download delivers them.
  VoiceClipOpener inPieces(Uint8List bytes) =>
      () => Stream.fromIterable([
        for (var at = 0; at < bytes.length; at += 700)
          Uint8List.sublistView(bytes, at, math.min(at + 700, bytes.length)),
      ]);

  Future<(Uint8List, List<bool>)> join(List<Uint8List> clips) async {
    final joined = <bool>[];
    final out = BytesBuilder();
    await joinVoiceMessages([
      for (final clip in clips) inPieces(clip),
    ], onClip: joined.add).forEach(out.add);
    return (out.takeBytes(), joined);
  }

  test('ordinary and fragmented clips keep every frame, in order', () async {
    final clips = [
      clip('plain.m4a'),
      clip('fragmented.m4a'),
      clip('apple.m4a'),
      clip('plain.m4a'),
    ];
    final (file, joined) = await join(clips);

    expect(joined, everyElement(isTrue));
    final expected = [for (final clip in clips) ...mp4Frames(clip).frames];
    final result = mp4Frames(file);
    // What ffprobe counts in each clip.
    expect(expected, hasLength(53 + 67 + 49 + 53));
    expect(result.frames, expected);
    expect(result.sampleRate, 48000);
    expect(
      result.duration,
      Duration(microseconds: expected.length * 1024 * 1000000 ~/ 48000),
    );
  });

  test('clips in another setup or format are left out', () async {
    final plain = clip('plain.m4a');
    final (file, joined) = await join([
      clip('firefox.wav'),
      plain,
      clip('plain_44100.m4a'),
      Uint8List(3),
      Uint8List.sublistView(plain, 0, plain.length - 40),
      plain,
    ]);

    expect(joined, [false, true, false, false, false, true]);
    final frames = mp4Frames(plain).frames;
    expect(mp4Frames(file).frames, [...frames, ...frames]);
  });

  test('no byte of a damaged clip makes it fail or outgrow the clip', () async {
    for (final name in ['plain.m4a', 'fragmented.m4a']) {
      final whole = clip(name);
      final random = math.Random(1);
      for (var i = 0; i < 2000; i++) {
        final damaged = Uint8List.fromList(whole);
        for (var j = 0; j < 4; j++) {
          damaged[8 + random.nextInt(whole.length - 8)] = random.nextInt(256);
        }
        try {
          final (file, _) = await join([damaged]);
          expect(file.length, lessThan(whole.length * 5));
        } on MessageException {
          // Left out.
        }
      }
    }
  });

  test('a download stops once a clip is known not to be MP4', () async {
    var pulled = 0;
    Stream<List<int>> wav() async* {
      for (var i = 0; i < 100; i++) {
        pulled++;
        yield Uint8List(700);
      }
    }

    await joinVoiceMessages([wav, inPieces(clip('plain.m4a'))]).drain<void>();
    expect(pulled, 1);
  });

  test('a clip past the size cap is left out', () async {
    final joined = <bool>[];
    await joinVoiceMessages(
      [inPieces(clip('apple.m4a')), inPieces(clip('plain.m4a'))],
      onClip: joined.add,
      maxClipBytes: clip('plain.m4a').length,
    ).drain<void>();
    expect(joined, [false, true]);
  });

  test('a larger group than the first clip\'s is named at the end', () async {
    await expectLater(
      join([
        clip('plain_44100.m4a'),
        clip('plain.m4a'),
        clip('firefox.wav'),
        clip('apple.m4a'),
      ]),
      throwsA(
        isA<VoiceClipsOutnumbered>().having((e) => e.clips, 'clips', [1, 3]),
      ),
    );
  });

  test('with nothing to join it says so', () async {
    await expectLater(
      join([clip('firefox.wav')]),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.voiceMessagesNoneJoined,
        ),
      ),
    );
  });

  test('a clip that fails to arrive fails the join', () async {
    await expectLater(
      joinVoiceMessages([
        inPieces(clip('plain.m4a')),
        () => Stream.error(StateError('gone')),
      ]).drain<void>(),
      throwsStateError,
    );
  });

  test('memory holds one clip at a time, however many there are', () async {
    // 4 MiB each, 1 GiB in all.
    const clips = 256;
    final large = largeMp4(clip('plain.m4a'), 4 << 20);
    var written = 0;
    var opened = 0;
    final before = ProcessInfo.currentRss;
    var most = before;
    Stream<List<int>> open() async* {
      // The clip before is written out in full before this one is fetched.
      expect(written, greaterThanOrEqualTo(opened * (4 << 20)));
      opened++;
      for (var at = 0; at < large.length; at += 1 << 16) {
        yield Uint8List.fromList(
          Uint8List.sublistView(
            large,
            at,
            math.min(at + (1 << 16), large.length),
          ),
        );
      }
    }

    await for (final part in joinVoiceMessages(List.filled(clips, open))) {
      written += part.length;
      most = math.max(most, ProcessInfo.currentRss);
    }
    expect(opened, clips);
    expect(written, greaterThan(clips * (4 << 20)));
    // Garbage waiting to be collected counts too, so this is far above one
    // clip, and far below them all.
    expect(most - before, lessThan(256 << 20));
  });
}
