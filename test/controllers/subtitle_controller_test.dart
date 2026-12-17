import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/subtitle_controller.dart';
import 'package:quark/models/subtitle_preferences.dart';
import 'package:quark/models/subtitle_track.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

const english = SubtitleTrack(
  relPath: 'Films/Movie.en.srt',
  name: 'Movie.en.srt',
  format: 'srt',
  language: 'en',
);
const englishForced = SubtitleTrack(
  relPath: 'Films/Movie.en.forced.srt',
  name: 'Movie.en.forced.srt',
  format: 'srt',
  language: 'en',
  forced: true,
);
const french = SubtitleTrack(
  relPath: 'Films/Movie.fr.vtt',
  name: 'Movie.fr.vtt',
  format: 'vtt',
  language: 'fr',
);
const untagged = SubtitleTrack(
  relPath: 'Films/Movie.srt',
  name: 'Movie.srt',
  format: 'srt',
);

List<SubtitleCue> cuesFor(SubtitleTrack track) => [
  SubtitleCue(
    start: Duration.zero,
    end: const Duration(seconds: 1),
    text: track.name,
  ),
];

/// A controller over fakes, recording what it saved.
class Harness {
  Harness({
    List<SubtitleTrack> tracks = const [englishForced, english, french],
    SubtitlePreferences preferences = const SubtitlePreferences(),
    this.failFetch = false,
    this.failList = false,
  }) : _tracks = tracks,
       _preferences = preferences;

  final List<SubtitleTrack> _tracks;
  final SubtitlePreferences _preferences;
  bool failFetch;
  bool failList;
  final saved = <SubtitlePreferences>[];
  final fetched = <String>[];

  late final controller = SubtitleController(
    relPath: 'Films/Movie.mkv',
    list: (relPath, {serial}) async {
      if (failList) throw ApiException(500, 'list');
      return _tracks;
    },
    fetchCues: (track, {serial}) async {
      fetched.add(track.relPath);
      if (failFetch) throw ApiException(404, 'fetch');
      return cuesFor(track);
    },
    loadPreferences: () async => _preferences,
    savePreferences: (p) async => saved.add(p),
  );
}

void main() {
  test(
    'with nothing remembered, lists the tracks and leaves them off',
    () async {
      final h = Harness();
      expect(h.controller.isLoading, isTrue);
      await h.controller.load();
      expect(h.controller.isLoading, isFalse);
      expect(h.controller.tracks, [englishForced, english, french]);
      expect(h.controller.selected, isNull);
      expect(h.controller.cues, isEmpty);
      expect(h.fetched, isEmpty);
    },
  );

  test(
    'turns on the remembered language, a full track before a forced one',
    () async {
      final h = Harness(
        preferences: const SubtitlePreferences(
          language: 'en',
          appearance: SubtitleAppearance(size: SubtitleSize.large),
        ),
      );
      await h.controller.load();
      expect(h.controller.selected, english);
      expect(h.controller.cues, cuesFor(english));
      expect(h.controller.appearance.size, SubtitleSize.large);
      expect(h.saved, isEmpty, reason: 'loading saves nothing');
    },
  );

  test('an untagged track is remembered as und', () async {
    final h = Harness(tracks: const [untagged, french]);
    await h.controller.load();
    await h.controller.select(untagged.relPath);
    expect(h.saved.single.language, 'und');

    final next = Harness(
      tracks: const [french, untagged],
      preferences: const SubtitlePreferences(language: 'und'),
    );
    await next.controller.load();
    expect(next.controller.selected, untagged);
  });

  test('a remembered language the video lacks stays off', () async {
    final h = Harness(preferences: const SubtitlePreferences(language: 'de'));
    await h.controller.load();
    expect(h.controller.selected, isNull);
  });

  test('select turns a track on and off and saves the language', () async {
    final h = Harness();
    await h.controller.load();
    await h.controller.select(french.relPath);
    expect(h.controller.selected, french);
    expect(h.controller.cues, cuesFor(french));
    await h.controller.select(null);
    expect(h.controller.selected, isNull);
    expect(h.controller.cues, isEmpty);
    expect(h.saved.map((p) => p.language), ['fr', null]);
  });

  test('setAppearance applies at once and keeps the language', () async {
    final h = Harness(preferences: const SubtitlePreferences(language: 'fr'));
    await h.controller.load();
    const look = SubtitleAppearance(
      color: SubtitleColor.yellow,
      edge: SubtitleEdge.box,
    );
    await h.controller.setAppearance(look);
    expect(h.controller.appearance, look);
    expect(h.saved.single.language, 'fr');
    expect(h.saved.single.appearance, look);
  });

  test('a track whose cues cannot be read goes off again and throws', () async {
    final h = Harness(failFetch: true);
    await h.controller.load();
    await expectLater(
      h.controller.select(english.relPath),
      throwsA(isA<ApiException>()),
    );
    expect(h.controller.selected, isNull);
    expect(h.controller.cues, isEmpty);
  });

  test('a failed remembered track does not fail load', () async {
    final h = Harness(
      failFetch: true,
      preferences: const SubtitlePreferences(language: 'en'),
    );
    await h.controller.load();
    expect(h.controller.selected, isNull);
  });

  test('a failed listing is kept for the panel to show', () async {
    final h = Harness(failList: true);
    await h.controller.load();
    expect(h.controller.listError, isA<ApiException>());
    expect(h.controller.tracks, isEmpty);
  });

  test('cues for a track no longer on are dropped', () async {
    final slow = Completer<List<SubtitleCue>>();
    final controller = SubtitleController(
      relPath: 'Films/Movie.mkv',
      list: (_, {serial}) async => const [english, french],
      fetchCues: (track, {serial}) =>
          track == english ? slow.future : Future.value(cuesFor(track)),
      loadPreferences: () async => const SubtitlePreferences(),
      savePreferences: (_) async {},
    );
    await controller.load();
    final first = controller.select(english.relPath);
    await controller.select(french.relPath);
    slow.complete(cuesFor(english));
    await first;
    expect(controller.selected, french);
    expect(controller.cues, cuesFor(french));
  });

  test('preferences round-trip through the settings JSON', () {
    const prefs = SubtitlePreferences(
      language: 'pt-br',
      appearance: SubtitleAppearance(
        size: SubtitleSize.small,
        color: SubtitleColor.yellow,
        edge: SubtitleEdge.box,
      ),
    );
    final back = SubtitlePreferences.fromJson(prefs.toJson());
    expect(back.language, 'pt-br');
    expect(back.appearance, prefs.appearance);
    expect(
      const SubtitlePreferences().toJson().containsKey('language'),
      isFalse,
    );
    final junk = SubtitlePreferences.fromJson({'size': 'huge', 'language': 7});
    expect(junk.language, isNull);
    expect(junk.appearance, const SubtitleAppearance());
    expect(SubtitlePreferences.fromJson(null).language, isNull);
  });

  test(
    'a track row names the language and tells same-language tracks apart',
    () {
      expect(english.toOption().label, 'English');
      expect(english.toOption().detail, 'Movie.en.srt');
      expect(englishForced.toOption().detail, 'Forced · Movie.en.forced.srt');
      expect(untagged.toOption().label, 'Unknown language');
      const regional = SubtitleTrack(
        relPath: 'a/M.pt-br.srt',
        name: 'M.pt-br.srt',
        format: 'srt',
        language: 'pt-br',
        hearingImpaired: true,
        label: 'Commentary',
      );
      expect(regional.toOption().label, 'Portuguese (BR)');
      expect(regional.toOption().detail, 'SDH · Commentary · M.pt-br.srt');
      expect(
        SubtitleTrack.fromJson({
          'relPath': 'a/M.xx.srt',
          'name': 'M.xx.srt',
          'format': 'srt',
          'language': 'xx',
          'label': '',
          'size': 10,
        }).toOption().label,
        'XX',
      );
    },
  );

  test(
    'embedded tracks parse from JSON, distinguish by id, and explain unavailable picture tracks',
    () {
      final embeddedText = SubtitleTrack.fromJson({
        'relPath': 'Films/Movie.mkv',
        'name': '',
        'format': 'vtt',
        'language': 'en',
        'default': true,
        'forced': true,
        'label': 'Commentary',
        'embedded': true,
        'track': 1,
        'codec': 'srt',
      });
      expect(embeddedText.id, 'Films/Movie.mkv#1');
      expect(embeddedText.isAvailable, isTrue);
      expect(embeddedText.toOption().id, 'Films/Movie.mkv#1');
      expect(embeddedText.toOption().label, 'English');
      expect(embeddedText.toOption().detail, 'Forced · Commentary · In video');
      expect(embeddedText.toOption().unavailableReason, isNull);

      final embeddedPgs = SubtitleTrack.fromJson({
        'relPath': 'Films/Movie.mkv',
        'name': '',
        'format': '',
        'language': 'ja',
        'embedded': true,
        'track': 2,
        'codec': 'pgs',
        'unavailable': true,
      });
      expect(embeddedPgs.id, 'Films/Movie.mkv#2');
      expect(embeddedPgs.isAvailable, isFalse);
      expect(embeddedPgs.toOption().label, 'Japanese');
      expect(embeddedPgs.toOption().detail, 'In video');
      expect(
        embeddedPgs.toOption().unavailableReason,
        "Not available — stored as pictures and can't be shown here.",
      );
    },
  );

  test(
    'remembered language picks embedded text tracks and skips unavailable image tracks',
    () async {
      const embeddedPgs = SubtitleTrack(
        relPath: 'Films/Movie.mkv',
        name: '',
        format: '',
        language: 'en',
        embedded: true,
        track: 1,
        codec: 'pgs',
        unavailable: true,
      );
      const embeddedCommentary = SubtitleTrack(
        relPath: 'Films/Movie.mkv',
        name: '',
        format: 'vtt',
        language: 'en',
        label: 'Commentary',
        embedded: true,
        track: 2,
        codec: 'ass',
      );
      const embeddedDefault = SubtitleTrack(
        relPath: 'Films/Movie.mkv',
        name: '',
        format: 'vtt',
        language: 'en',
        isDefault: true,
        embedded: true,
        track: 3,
        codec: 'srt',
      );
      final h = Harness(
        tracks: const [embeddedPgs, embeddedCommentary, embeddedDefault],
        preferences: const SubtitlePreferences(language: 'en'),
      );
      await h.controller.load();
      expect(h.controller.selected, embeddedDefault);

      // Selecting an unavailable track leaves current selection untouched.
      await h.controller.select(embeddedPgs.id);
      expect(h.controller.selected, embeddedDefault);

      // Switching between two embedded tracks in the same video uses id.
      await h.controller.select(embeddedCommentary.id);
      expect(h.controller.selected, embeddedCommentary);
    },
  );
}
