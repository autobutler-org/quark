// cspell:ignore Karajan Berliner Philharmoniker moto
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/classical_music_controller.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';

void main() {
  test(
    'ClassicalComposerController splits grouped works and untagged tracks',
    () async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      final controller = ClassicalComposerController(
        composer: 'Ludwig van Beethoven',
        events: events.stream,
        listWorks: ({String? composer}) async => const [
          MusicWork(
            workKey: 'mb:sym5',
            title: 'Symphony No. 5 in C minor, Op. 67',
            composer: 'Ludwig van Beethoven',
            recordingCount: 2,
            trackCount: 8,
          ),
        ],
        listTracks: ({String? composer}) async => const [
          MusicTrack(
            relPath: 'sym5/01.flac',
            title: 'I. Allegro con brio',
            composer: 'Ludwig van Beethoven',
            workKey: 'mb:sym5',
          ),
          MusicTrack(
            relPath: 'bagatelle.flac',
            title: 'Für Elise',
            composer: 'Ludwig van Beethoven',
          ),
        ],
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.loaded, isTrue);
      expect(controller.error, isNull);
      expect(controller.works.length, 1);
      expect(controller.otherTracks.map((t) => t.relPath), ['bagatelle.flac']);
    },
  );

  test(
    'ClassicalWorkController loads detail, toggles expansion, and surfaces errors',
    () async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      var shouldFail = false;
      final controller = ClassicalWorkController(
        workKey: 'mb:sym5',
        events: events.stream,
        getWork: (key) async {
          if (shouldFail) throw const ApiException(404, 'load classical work');
          return const MusicWorkDetail(
            workKey: 'mb:sym5',
            title: 'Symphony No. 5 in C minor, Op. 67',
            composer: 'Ludwig van Beethoven',
            recordings: [
              MusicRecording(
                recordingKey: 'rec-karajan',
                albumTitle: 'Beethoven 5',
                year: 1963,
                conductor: 'Herbert von Karajan',
                ensemble: 'Berliner Philharmoniker',
                movements: [
                  MusicTrack(
                    relPath: '01.flac',
                    title: 'I. Allegro con brio',
                    movementName: 'I. Allegro con brio',
                    movementNo: 1,
                  ),
                ],
              ),
            ],
          );
        },
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.detail?.recordings.length, 1);
      expect(controller.isExpanded('rec-karajan'), isFalse);
      controller.toggleExpanded('rec-karajan');
      expect(controller.isExpanded('rec-karajan'), isTrue);

      shouldFail = true;
      await controller.refresh();
      expect(controller.error, isA<ApiException>());
      expect(
        Errors.classicalWork(controller.error),
        Errors.classicalWorkNotFound,
      );
    },
  );

  test(
    'MusicController loads composers and works only when hasClassical is true',
    () async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      var composerCalls = 0;
      var hasClassical = false;
      final controller = MusicController(
        events: events.stream,
        listTracks: ({albumKey, artist, genre}) async => const [],
        listAlbums: ({artist}) async => const [],
        listArtists: () async => const [],
        listGenres: () async => const [],
        listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
            const [],
        listPlaylists: () async => const [],
        status: () async =>
            MusicStatus(trackCount: 3, hasClassical: hasClassical),
        listComposers: () async {
          composerCalls++;
          return const [
            MusicComposer(
              name: 'Ludwig van Beethoven',
              workCount: 1,
              trackCount: 3,
            ),
          ];
        },
        listWorks: ({composer}) async => const [
          MusicWork(
            workKey: 'mb:sym5',
            title: 'Symphony No. 5 in C minor, Op. 67',
            composer: 'Ludwig van Beethoven',
            recordingCount: 1,
            trackCount: 3,
          ),
        ],
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.hasClassical, isFalse);
      expect(composerCalls, 0);

      hasClassical = true;
      await controller.refresh();
      expect(controller.hasClassical, isTrue);
      expect(composerCalls, 1);
      expect(controller.composers.single.name, 'Ludwig van Beethoven');
      expect(controller.works.single.workKey, 'mb:sym5');
    },
  );

  test(
    'ClassicalPersonController loads composed works and performed recordings',
    () async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      var calls = 0;
      final controller = ClassicalPersonController(
        name: 'Leonard Bernstein',
        events: events.stream,
        getPerson: (name) async {
          calls++;
          return MusicPersonDetail(
            name: name,
            worksComposed: const [
              MusicWork(workKey: 'nm:wss', title: 'West Side Story'),
            ],
            recordingsPerformed: const [
              MusicPersonRecording(role: 'conductor', recordingKey: 'rec-1'),
            ],
          );
        },
      );
      addTearDown(controller.dispose);

      expect(controller.hasCredits, isFalse);
      await controller.refresh();
      expect(controller.worksComposed.single.title, 'West Side Story');
      expect(controller.recordingsPerformed.single.role, 'conductor');
      expect(controller.hasCredits, isTrue);
      expect(controller.error, isNull);

      events.add(const FileEvent(kind: 'music_library_changed', path: ''));
      await Future<void>.delayed(Duration.zero);
      expect(calls, 2);
    },
  );

  test(
    'ClassicalPersonController treats an unknown musician as no credits',
    () async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      Object failure = const ApiException(404);
      final controller = ClassicalPersonController(
        name: 'Nobody',
        events: events.stream,
        getPerson: (name) async => throw failure,
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.hasCredits, isFalse);
      expect(controller.error, isNull);

      failure = const ApiException(500);
      await controller.refresh();
      expect(controller.error, isA<ApiException>());
    },
  );
}
