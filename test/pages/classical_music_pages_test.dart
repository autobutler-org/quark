// cspell:ignore Karajan Kleiber Berliner Philharmoniker Wiener moto Frédéric Argerich Mahler Bernstein
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/classical_music_controller.dart';
import 'package:quark/controllers/music_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/pages/classical_composer_page.dart';
import 'package:quark/pages/classical_work_page.dart';
import 'package:quark/pages/music_artist_page.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _routerApp({required Widget child, List<String>? navigated}) {
  final router = GoRouter(
    initialLocation: '/test',
    routes: [
      GoRoute(path: '/test', builder: (_, _) => child),
      GoRoute(
        path: '/:rest(.*)',
        builder: (_, state) {
          navigated?.add(state.uri.toString());
          return const Scaffold(body: Text('navigated'));
        },
      ),
    ],
  );
  return MaterialApp.router(
    theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
    routerConfig: router,
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppSettings.instance.refreshInterval.value = 15;
    AppSettings.instance.isAdmin.value = false;
  });
  testWidgets(
    'ClassicalComposerPage shows Works and Albums & other tracks without ever being empty',
    (tester) async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      final navigated = <String>[];
      final controller = ClassicalComposerController(
        composer: 'Frédéric Chopin',
        events: events.stream,
        listWorks: ({String? composer}) async => const [],
        listTracks: ({String? composer}) async => const [
          MusicTrack(
            relPath: 'chopin/nocturne.flac',
            title: 'Nocturne in E-flat major, Op. 9 No. 2',
            artist: 'Martha Argerich',
            composer: 'Frédéric Chopin',
          ),
        ],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _routerApp(
          navigated: navigated,
          child: ClassicalComposerPage(
            name: 'Frédéric Chopin',
            controller: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Albums & other tracks'), findsOneWidget);
      expect(
        find.text('Nocturne in E-flat major, Op. 9 No. 2'),
        findsOneWidget,
      );
      expect(find.text('No tracks found for this composer'), findsNothing);
    },
  );

  testWidgets(
    'ClassicalWorkPage renders recordings and Play whole work turns shuffle off',
    (tester) async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);
      final navigated = <String>[];
      final queue = PlayQueueController(owner: () => 'test', persist: false);
      queue.setShuffleMode(MusicQueueShuffleMode.trueShuffle);
      expect(queue.shuffle, isTrue);

      final controller = ClassicalWorkController(
        workKey: 'mb:sym5',
        events: events.stream,
        getWork: (_) async => const MusicWorkDetail(
          workKey: 'mb:sym5',
          title: 'Symphony No. 5 in C minor, Op. 67',
          composer: 'Ludwig van Beethoven',
          recordings: [
            MusicRecording(
              recordingKey: 'rec-karajan',
              albumKey: 'alb-1',
              albumTitle: 'Beethoven: Symphonies 5 & 7',
              year: 1963,
              conductor: 'Herbert von Karajan',
              ensemble: 'Berliner Philharmoniker',
              durationMs: 1_993_000,
              movements: [
                MusicTrack(
                  relPath: 'karajan/01.flac',
                  title: 'I. Allegro con brio',
                  movementName: 'I. Allegro con brio',
                  movementNo: 1,
                  durationMs: 441_000,
                ),
                MusicTrack(
                  relPath: 'karajan/02.flac',
                  title: 'II. Andante con moto',
                  movementName: 'II. Andante con moto',
                  movementNo: 2,
                  durationMs: 588_000,
                ),
              ],
            ),
            MusicRecording(
              recordingKey: 'rec-kleiber',
              albumKey: 'alb-2',
              albumTitle: 'Symphonies 5 & 7',
              year: 1975,
              conductor: 'Carlos Kleiber',
              ensemble: 'Wiener Philharmoniker',
              durationMs: 1_980_000,
              movements: [
                MusicTrack(
                  relPath: 'kleiber/01.flac',
                  title: 'I. Allegro con brio',
                  movementName: 'I. Allegro con brio',
                  movementNo: 1,
                ),
              ],
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _routerApp(
          navigated: navigated,
          child: ClassicalWorkPage(
            workKey: 'mb:sym5',
            controller: controller,
            queue: queue,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Berliner Philharmoniker · Herbert von Karajan'),
        findsOneWidget,
      );
      expect(
        find.text('Wiener Philharmoniker · Carlos Kleiber'),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('classical_recording_play_rec-karajan')),
      );
      await tester.pumpAndSettle();

      expect(queue.shuffle, isFalse);
      expect(queue.current?.relPath, 'karajan/01.flac');
      expect(queue.upcoming().map((t) => t.relPath), ['karajan/02.flac']);
      expect(navigated.last, contains('/view/karajan/01.flac'));
    },
  );

  testWidgets(
    'MusicPage hides Composers and Works tabs when hasClassical is false and shows them when true',
    (tester) async {
      final events = StreamController<FileEvent>.broadcast();
      addTearDown(events.close);

      MusicController makeController({required bool hasClassical}) =>
          MusicController(
            events: events.stream,
            listTracks: ({albumKey, artist, genre}) async => const [
              MusicTrack(relPath: 'song.flac', title: 'Song'),
            ],
            listAlbums: ({artist}) async => const [],
            listArtists: () async => const [],
            listGenres: () async => const [],
            listHistory: ({sort = MusicHistorySort.recent, limit}) async =>
                const [],
            listPlaylists: () async => const [],
            status: () async =>
                MusicStatus(trackCount: 1, hasClassical: hasClassical),
            listComposers: () async => const [
              MusicComposer(
                name: 'Ludwig van Beethoven',
                workCount: 1,
                trackCount: 1,
              ),
            ],
            listWorks: ({composer}) async => const [
              MusicWork(
                workKey: 'mb:sym5',
                title: 'Symphony No. 5 in C minor, Op. 67',
                composer: 'Ludwig van Beethoven',
                recordingCount: 1,
                trackCount: 1,
              ),
            ],
          );

      final popController = makeController(hasClassical: false);
      addTearDown(popController.dispose);
      await tester.pumpWidget(
        _routerApp(
          child: MusicPage(tab: MusicTab.songs, controller: popController),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tab_composers')), findsNothing);
      expect(find.byKey(const ValueKey('tab_works')), findsNothing);

      final classicalController = makeController(hasClassical: true);
      addTearDown(classicalController.dispose);
      await tester.pumpWidget(
        _routerApp(
          child: MusicPage(
            tab: MusicTab.composers,
            controller: classicalController,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tab_composers')), findsOneWidget);
      expect(find.byKey(const ValueKey('tab_works')), findsOneWidget);
      expect(find.text('Ludwig van Beethoven'), findsOneWidget);
    },
  );

  group('MusicArtistPage classical credits', () {
    late StreamController<FileEvent> events;
    setUp(() => events = StreamController<FileEvent>.broadcast());
    tearDown(() => events.close());

    MusicController albums(List<MusicAlbum> albums) {
      final c = MusicController(
        artist: 'Leonard Bernstein',
        listTracks: ({albumKey, artist, genre}) async => const [],
        listAlbums: ({artist}) async => albums,
        events: events.stream,
      );
      addTearDown(c.dispose);
      return c;
    }

    ClassicalPersonController person(GetClassicalPersonFn getPerson) {
      final c = ClassicalPersonController(
        name: 'Leonard Bernstein',
        getPerson: getPerson,
        events: events.stream,
      );
      addTearDown(c.dispose);
      return c;
    }

    const detail = MusicPersonDetail(
      name: 'Leonard Bernstein',
      worksComposed: [MusicWork(workKey: 'nm:wss', title: 'West Side Story')],
      recordingsPerformed: [
        MusicPersonRecording(
          role: 'conductor',
          recordingKey: 'rec-mahler5',
          workKey: 'mb:mahler5',
          workTitle: 'Symphony No. 5',
          composer: 'Gustav Mahler',
          year: 1987,
        ),
        MusicPersonRecording(
          role: 'soloist',
          instrument: 'piano',
          recordingKey: 'alb-recital',
          albumKey: 'alb-recital',
          workTitle: 'Recital',
          albumTitle: 'Recital',
        ),
      ],
    );

    testWidgets(
      'a conductor with no album of their own sees only the classical tabs',
      (tester) async {
        final navigated = <String>[];
        await tester.pumpWidget(
          _routerApp(
            navigated: navigated,
            child: MusicArtistPage(
              name: 'Leonard Bernstein',
              controller: albums(const []),
              personController: person((_) async => detail),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Albums'), findsNothing);
        expect(find.text('Songs'), findsNothing);
        expect(find.text('Works composed'), findsOneWidget);
        expect(find.text('West Side Story'), findsOneWidget);

        await tester.tap(find.text('Recordings'));
        await tester.pumpAndSettle();
        expect(find.text('Conductor · Gustav Mahler · 1987'), findsOneWidget);
        expect(find.text('Piano'), findsOneWidget);

        await tester.tap(
          find.byKey(
            const ValueKey('classical_person_recording_conductor_rec-mahler5'),
          ),
        );
        await tester.pumpAndSettle();
        expect(navigated.last, AppRoutes.musicWork('mb:mahler5'));
      },
    );

    testWidgets('a recording with no work opens its album', (tester) async {
      final navigated = <String>[];
      await tester.pumpWidget(
        _routerApp(
          navigated: navigated,
          child: MusicArtistPage(
            name: 'Leonard Bernstein',
            controller: albums(const []),
            personController: person((_) async => detail),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recordings'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey('classical_person_recording_soloist_alb-recital'),
        ),
      );
      await tester.pumpAndSettle();
      expect(navigated.last, AppRoutes.musicAlbum('alb-recital'));
    });

    testWidgets('an album artist keeps Albums and Songs beside the credits', (
      tester,
    ) async {
      await tester.pumpWidget(
        _routerApp(
          child: MusicArtistPage(
            name: 'Leonard Bernstein',
            controller: albums(const [
              MusicAlbum(
                key: 'candide',
                title: 'Candide',
                albumArtist: 'Leonard Bernstein',
                trackCount: 1,
              ),
            ]),
            personController: person((_) async => detail),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Albums'), findsOneWidget);
      expect(find.text('Songs'), findsOneWidget);
      expect(find.text('Works composed'), findsOneWidget);
      expect(find.text('Recordings'), findsOneWidget);
      expect(find.text('Candide'), findsOneWidget);
    });

    testWidgets('an artist with no classical credits sees the two usual tabs', (
      tester,
    ) async {
      await tester.pumpWidget(
        _routerApp(
          child: MusicArtistPage(
            name: 'Leonard Bernstein',
            controller: albums(const []),
            personController: person(
              (_) async => throw const ApiException(404),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Albums'), findsOneWidget);
      expect(find.text('Songs'), findsOneWidget);
      expect(find.text('Works composed'), findsNothing);
      expect(find.text('Recordings'), findsNothing);
    });
  });
}
