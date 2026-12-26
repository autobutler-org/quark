import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/lyrics_lookup_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The online lyrics lookup API: the household's switch, one song's lookup,
/// and saving what was found.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('reads and saves the household switch', () async {
    answer(200, {'enabled': false, 'service': 'LRCLIB', 'host': 'lrclib.net'});
    final settings = await LyricsLookupService.getSettings();

    expect(requests.single.method, 'GET');
    expect(
      requests.single.url.path,
      '$apiBasePath/music/lyrics/lookup/settings',
    );
    expect(settings.enabled, isFalse);
    expect(settings.service, 'LRCLIB');
    expect(settings.host, 'lrclib.net');

    requests.clear();
    answer(200, {'enabled': true, 'service': 'LRCLIB', 'host': 'lrclib.net'});
    final saved = await LyricsLookupService.setEnabled(true);

    expect(requests.single.method, 'PUT');
    expect(
      requests.single.url.path,
      '$apiBasePath/music/lyrics/lookup/settings',
    );
    expect(jsonDecode(requests.single.body), {'enabled': true});
    expect(saved.enabled, isTrue);
  });

  test('a missing switch reads as off', () {
    expect(LyricsLookupSettings.fromJson(const {}).enabled, isFalse);
  });

  test('looks one song up with only the confirmed details', () async {
    answer(200, {
      'status': 'found',
      'synced': true,
      'lines': [
        {'timeMs': 27100, 'text': 'Listen to the wind blow'},
      ],
    });

    final result = await LyricsLookupService.lookup(
      relPath: 'Music/chain.mp3',
      serial: 'STICK',
      title: 'The Chain',
      artist: 'Fleetwood Mac',
      album: 'Rumours',
      length: const Duration(milliseconds: 269400),
    );

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/music/lyrics/lookup');
    expect(jsonDecode(requests.single.body), {
      'serial': 'STICK',
      'relPath': 'Music/chain.mp3',
      'title': 'The Chain',
      'artist': 'Fleetwood Mac',
      'album': 'Rumours',
      'durationSeconds': 269.4,
    });
    expect(result.outcome, LyricsLookupOutcome.found);
    expect(result.synced, isTrue);
    expect(result.lines, [
      (
        time: const Duration(milliseconds: 27100),
        text: 'Listen to the wind blow',
      ),
    ]);
  });

  test('reads not found, instrumental, and an unknown status', () {
    LyricsLookupOutcome outcome(Map<String, dynamic> json) =>
        LyricsLookupResult.fromJson(json).outcome;

    expect(
      outcome({'status': 'not_found', 'lines': <Object>[]}),
      LyricsLookupOutcome.notFound,
    );
    expect(
      outcome({'status': 'instrumental', 'lines': <Object>[]}),
      LyricsLookupOutcome.instrumental,
    );
    expect(outcome({'status': 'later'}), LyricsLookupOutcome.notFound);
    expect(
      outcome({'status': 'found', 'lines': <Object>[]}),
      LyricsLookupOutcome.notFound,
    );
  });

  test('saves what was found and returns the track\'s lyrics', () async {
    answer(200, {
      'lyrics': {
        'source': 'lrc',
        'synced': false,
        'lines': [
          {'timeMs': 0, 'text': 'One'},
        ],
      },
      'editable': true,
      'canEmbed': true,
    });

    final lyrics = await LyricsLookupService.save(relPath: 'Music/song.mp3');

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/music/lyrics/lookup/save');
    expect(jsonDecode(requests.single.body), {
      'serial': '',
      'relPath': 'Music/song.mp3',
    });
    expect(lyrics.source, 'lrc');
    expect(lyrics.hasLyrics, isTrue);
  });

  test('a refusal carries its status', () async {
    for (final status in [403, 429, 502, 504]) {
      answer(status, {'error': 'no'});
      await expectLater(
        LyricsLookupService.lookup(relPath: 'a.mp3', title: 'A', artist: 'B'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'status', status),
        ),
      );
    }
    answer(409, {'error': 'exists'});
    await expectLater(
      LyricsLookupService.save(relPath: 'a.mp3'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 409)),
    );
  });
}
