import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/lyrics_lookup_controller.dart';
import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _on = LyricsLookupSettings(
  enabled: true,
  service: 'LRCLIB',
  host: 'lrclib.net',
);

const _chain = MusicTrack(
  relPath: 'Music/Private Folder/01 chain.mp3',
  serial: 'STICK',
  title: 'The Chain',
  artist: 'Fleetwood Mac',
  album: 'Rumours',
  durationMs: 269400,
);

const _found = LyricsLookupResult(
  outcome: LyricsLookupOutcome.found,
  lines: [(time: Duration.zero, text: 'Listen to the wind blow')],
);

const _saved = MusicLyrics(source: 'lrc', synced: false, lines: []);

/// What the fake search was asked, in order.
typedef _Sent = ({
  String relPath,
  String serial,
  String title,
  String artist,
  String album,
  Duration length,
});

/// The audio player's online lyrics lookup.
void main() {
  late List<_Sent> sent;
  late List<String> saves;
  late int savedCalls;

  LyricsLookupController controller({
    LyricsLookupSettings settings = _on,
    Future<LyricsLookupResult> Function()? result,
    Future<MusicLyrics> Function()? save,
    Object? settingsError,
  }) {
    final c = LyricsLookupController(
      onSaved: () => savedCalls++,
      getSettings: () async {
        if (settingsError != null) throw settingsError;
        return settings;
      },
      search:
          ({
            required relPath,
            required title,
            required artist,
            serial = '',
            album = '',
            length = Duration.zero,
          }) {
            sent.add((
              relPath: relPath,
              serial: serial,
              title: title,
              artist: artist,
              album: album,
              length: length,
            ));
            return result?.call() ?? Future.value(_found);
          },
      save: ({required relPath, serial = ''}) {
        saves.add('$serial:$relPath');
        return save?.call() ?? Future.value(_saved);
      },
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    sent = [];
    saves = [];
    savedCalls = 0;
  });

  test('off until the Quark says the household turned it on', () async {
    final c = controller()..show(_chain);
    expect(c.enabled, isFalse);

    await c.loadSettings();
    expect(c.enabled, isTrue);
    expect(c.service, 'LRCLIB');
    expect(c.host, 'lrclib.net');

    final off = controller(settings: const LyricsLookupSettings())
      ..show(_chain);
    await off.loadSettings();
    expect(off.enabled, isFalse);

    final failed = controller(settingsError: const ApiException(500))
      ..show(_chain);
    await failed.loadSettings();
    expect(failed.enabled, isFalse);
  });

  test('showing a track and opening the details send nothing', () async {
    final c = controller();
    await c.loadSettings();
    c.show(_chain);
    c.start();

    expect(c.stage, LyricsLookupStage.confirm);
    expect(c.details.title, 'The Chain');
    expect(c.details.artist, 'Fleetwood Mac');
    expect(c.details.album, 'Rumours');
    expect(c.details.length, const Duration(milliseconds: 269400));
    expect(sent, isEmpty);

    c.cancel();
    expect(c.stage, LyricsLookupStage.offer);
    expect(sent, isEmpty);
  });

  test('a file name is never offered as the title', () {
    const untagged = MusicTrack(
      relPath: 'Recordings/Call with Dr Reyes 2026-03-02.m4a',
      title: 'Call with Dr Reyes 2026-03-02',
    );
    final details = LyricsLookupController.detailsFor(untagged);
    expect(details.title, isEmpty);
    expect(details.artist, isEmpty);
    expect(details.isComplete, isFalse);

    // A title with no artist beside it is not trusted either.
    const noArtist = MusicTrack(relPath: 'a/b.mp3', title: 'Something');
    expect(LyricsLookupController.detailsFor(noArtist).title, isEmpty);
  });

  test('searches with the details the person confirmed', () async {
    final c = controller()..show(_chain);
    c.start();
    await c.search(
      const LyricsLookupDetails(
        title: ' The Chain ',
        artist: 'Fleetwood Mac',
        album: '',
        length: Duration(seconds: 269),
      ),
    );

    expect(sent, [
      (
        relPath: 'Music/Private Folder/01 chain.mp3',
        serial: 'STICK',
        title: 'The Chain',
        artist: 'Fleetwood Mac',
        album: '',
        length: const Duration(seconds: 269),
      ),
    ]);
    expect(c.stage, LyricsLookupStage.found);
    expect(c.lines.single.text, 'Listen to the wind blow');
    expect(c.details.album, isEmpty);
    expect(saves, isEmpty);
  });

  test('incomplete details are not sent', () async {
    final c = controller()..show(_chain);
    await c.search(const LyricsLookupDetails(title: 'Song'));
    expect(sent, isEmpty);
    expect(c.stage, LyricsLookupStage.offer);
  });

  test('not found and instrumental each get their step', () async {
    for (final (outcome, stage) in [
      (LyricsLookupOutcome.notFound, LyricsLookupStage.notFound),
      (LyricsLookupOutcome.instrumental, LyricsLookupStage.instrumental),
    ]) {
      final c = controller(
        result: () async => LyricsLookupResult(outcome: outcome),
      )..show(_chain);
      await c.search(c.details);
      expect(c.stage, stage);
      expect(c.lines, isEmpty);
      expect(c.error, isNull);
    }
  });

  test('a failed search returns to the details with a plain reason', () async {
    for (final (status, text) in [
      (429, Errors.lyricsLookupBusy),
      (504, Errors.lyricsLookupNoAnswer),
      (502, Errors.lyricsLookupNoAnswer),
      (403, Errors.lyricsLookupOff),
      (500, Errors.message(const ApiException(500), 'look up the lyrics')),
    ]) {
      final c = controller(result: () async => throw ApiException(status))
        ..show(_chain);
      await c.search(c.details);
      expect(c.stage, LyricsLookupStage.confirm, reason: '$status');
      expect(c.error, text, reason: '$status');
    }
  });

  test('saves only when asked, then tells the player', () async {
    final c = controller()..show(_chain);
    await c.save();
    expect(saves, isEmpty, reason: 'nothing found yet');

    await c.search(c.details);
    expect(saves, isEmpty);
    expect(savedCalls, 0);

    await c.save();
    expect(saves, ['STICK:Music/Private Folder/01 chain.mp3']);
    expect(savedCalls, 1);
    expect(c.stage, LyricsLookupStage.offer);
  });

  test('a failed save stays on what was found', () async {
    final c = controller(save: () async => throw const ApiException(409))
      ..show(_chain);
    await c.search(c.details);
    await c.save();

    expect(c.stage, LyricsLookupStage.found);
    expect(c.isSaving, isFalse);
    expect(c.error, Errors.lyricsAlreadySaved);
    expect(savedCalls, 0);
  });

  test('a search overtaken by another track is dropped', () async {
    final pending = Completer<LyricsLookupResult>();
    final c = controller(result: () => pending.future)..show(_chain);
    final searching = c.search(c.details);
    expect(c.stage, LyricsLookupStage.searching);

    c.show(const MusicTrack(relPath: 'Music/other.mp3', title: 'Other'));
    pending.complete(_found);
    await searching;

    expect(c.stage, LyricsLookupStage.offer);
    expect(c.lines, isEmpty);
  });
}
