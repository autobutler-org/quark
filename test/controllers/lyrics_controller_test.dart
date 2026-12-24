import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/error_text.dart';

/// The audio player's lyrics (#4767): loading a track's, keeping the latest
/// when the queue moves on mid-load, and a failure the user can read.
void main() {
  const one = MusicTrack(relPath: 'Music/one.mp3', title: 'One');
  const two = MusicTrack(relPath: 'Music/two.mp3', serial: 'USB1');

  MusicLyrics lyricsOf(
    String text, {
    bool editable = false,
    bool canEmbed = false,
  }) => MusicLyrics(
    source: 'lrc',
    synced: true,
    editable: editable,
    canEmbed: canEmbed,
    lines: [(time: const Duration(seconds: 3), text: text)],
  );

  test('loads a track\'s lines and permissions, once', () async {
    final asked = <(String, String?)>[];
    final controller = LyricsController(
      fetch: ({required relPath, serial}) async {
        asked.add((relPath, serial));
        return lyricsOf('hello', editable: true, canEmbed: true);
      },
    );

    final load = controller.load(two);
    expect(controller.isLoading, isTrue);
    await load;
    await controller.load(two);

    expect(asked, [('Music/two.mp3', 'USB1')]);
    expect(controller.isLoading, isFalse);
    expect(controller.source, 'lrc');
    expect(controller.synced, isTrue);
    expect(controller.editable, isTrue);
    expect(controller.canEmbed, isTrue);
    expect(controller.lines.single.text, 'hello');
    expect(controller.lines.single.time, const Duration(seconds: 3));
  });

  test('a track without lyrics keeps editable and canEmbed flags', () async {
    final controller = LyricsController(
      fetch: ({required relPath, serial}) async => const MusicLyrics(
        source: '',
        synced: false,
        lines: [],
        editable: true,
        canEmbed: false,
      ),
    );
    await controller.load(one);

    expect(controller.lines, isEmpty);
    expect(controller.synced, isFalse);
    expect(controller.editable, isTrue);
    expect(controller.canEmbed, isFalse);
    expect(controller.error, isNull);
  });

  test('a load overtaken by the next track is dropped', () async {
    final slow = Completer<MusicLyrics?>();
    final controller = LyricsController(
      fetch: ({required relPath, serial}) =>
          relPath == one.relPath ? slow.future : Future.value(lyricsOf('two')),
    );

    final first = controller.load(one);
    await controller.load(two);
    slow.complete(lyricsOf('one'));
    await first;

    expect(controller.lines.single.text, 'two');
  });

  test('a failure is a sentence, and the next load tries again', () async {
    var fail = true;
    final controller = LyricsController(
      fetch: ({required relPath, serial}) async {
        if (fail) throw ApiException(500, 'read lyrics');
        return lyricsOf('back');
      },
    );

    await controller.load(one);
    expect(
      controller.error,
      Errors.message(ApiException(500, ''), 'load the lyrics'),
    );
    expect(controller.lines, isEmpty);

    fail = false;
    await controller.load(one);
    expect(controller.error, isNull);
    expect(controller.lines.single.text, 'back');
  });
}
