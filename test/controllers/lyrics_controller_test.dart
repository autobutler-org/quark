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

  // #5445: the lyrics editor.
  group('editing', () {
    test('the editor\'s text keeps each synced line\'s time', () async {
      final controller = LyricsController(
        fetch: ({required relPath, serial}) async => const MusicLyrics(
          source: 'embedded',
          synced: true,
          lines: [
            (time: Duration(milliseconds: 1500), text: 'Hello'),
            (time: Duration(minutes: 61, seconds: 5), text: ''),
          ],
        ),
      );
      await controller.load(one);

      expect(controller.editText, '[00:01.50]Hello\n[61:05.00]');
      expect(controller.canRemove, isFalse);
    });

    test('plain lyrics are edited as plain lines', () async {
      final controller = LyricsController(
        fetch: ({required relPath, serial}) async => const MusicLyrics(
          source: 'lrc',
          synced: false,
          lines: [
            (time: Duration.zero, text: 'Hello'),
            (time: Duration.zero, text: 'World'),
          ],
        ),
      );
      await controller.load(one);

      expect(controller.editText, 'Hello\nWorld');
      expect(controller.canRemove, isTrue);
    });

    test(
      'save sends the text for the track and shows what came back',
      () async {
        final sent = <(String, String?, String)>[];
        final controller = LyricsController(
          fetch: ({required relPath, serial}) async => null,
          save: ({required relPath, required text, serial}) async {
            sent.add((relPath, serial, text));
            return lyricsOf('saved', editable: true);
          },
        );
        await controller.load(two);

        final save = controller.save(two, 'saved');
        expect(controller.isSaving, isTrue);
        expect(await save, isTrue);

        expect(sent, [('Music/two.mp3', 'USB1', 'saved')]);
        expect(controller.isSaving, isFalse);
        expect(controller.saveError, isNull);
        expect(controller.lines.single.text, 'saved');
        expect(controller.source, 'lrc');
        expect(controller.editable, isTrue);
      },
    );

    test(
      'a save for a song the queue left behind changes nothing shown',
      () async {
        final slow = Completer<MusicLyrics>();
        final controller = LyricsController(
          fetch: ({required relPath, serial}) async =>
              relPath == two.relPath ? lyricsOf('two') : null,
          save: ({required relPath, required text, serial}) => slow.future,
        );
        await controller.load(one);

        final save = controller.save(one, 'for one');
        await controller.load(two);
        slow.complete(lyricsOf('for one'));

        expect(await save, isTrue);
        expect(controller.lines.single.text, 'two');
      },
    );

    test('a failed save is a sentence and keeps the lyrics shown', () async {
      Object failure = ApiException(413, 'save lyrics');
      final controller = LyricsController(
        fetch: ({required relPath, serial}) async => lyricsOf('kept'),
        save: ({required relPath, required text, serial}) async =>
            throw failure,
      );
      await controller.load(one);

      expect(await controller.save(one, 'long'), isFalse);
      expect(controller.saveError, Errors.lyricsTooLong);
      expect(controller.lines.single.text, 'kept');
      expect(controller.isSaving, isFalse);

      failure = ApiException(500, 'save lyrics');
      expect(await controller.save(one, 'again'), isFalse);
      expect(
        controller.saveError,
        Errors.message(ApiException(500, ''), 'save the lyrics'),
      );

      controller.clearSaveError();
      expect(controller.saveError, isNull);
    });

    test('remove takes the lyrics file away and loads what is left', () async {
      final removed = <(String, String?)>[];
      MusicLyrics? onDisk = lyricsOf('file');
      final controller = LyricsController(
        fetch: ({required relPath, serial}) async => onDisk,
        remove: ({required relPath, serial}) async {
          removed.add((relPath, serial));
          onDisk = const MusicLyrics(
            source: 'embedded',
            synced: false,
            lines: [(time: Duration.zero, text: 'inside the song')],
          );
        },
      );
      await controller.load(one);

      expect(await controller.remove(one), isTrue);

      expect(removed, [('Music/one.mp3', null)]);
      expect(controller.lines.single.text, 'inside the song');
      expect(controller.canRemove, isFalse);
    });

    test('a failed remove is a sentence and keeps the lyrics shown', () async {
      final controller = LyricsController(
        fetch: ({required relPath, serial}) async => lyricsOf('kept'),
        remove: ({required relPath, serial}) async =>
            throw ApiException(500, 'remove lyrics'),
      );
      await controller.load(one);

      expect(await controller.remove(one), isFalse);
      expect(
        controller.saveError,
        Errors.message(ApiException(500, ''), 'remove the lyrics'),
      );
      expect(controller.lines.single.text, 'kept');
    });
  });
}
