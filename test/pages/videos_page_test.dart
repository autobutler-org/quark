import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/theater_controller.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/theater.dart';
import 'package:quark/pages/videos_page.dart';
import 'package:quark/pages/videos_show_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/close_file.dart';
import '../support/tap_target_guidelines.dart' as tap;

TheaterVideo _video(String path, {bool watched = false}) => TheaterVideo(
  relPath: path,
  name: path.split('/').last,
  state: PlaybackPosition(watched: watched),
);

final _theater = Theater(
  movies: [
    TheaterMovie(
      video: _video('Movies/Heist (2019).mp4', watched: true),
      title: 'Heist',
      year: 2019,
    ),
  ],
  shows: [
    TheaterShow(
      title: 'Harbor',
      relPath: 'TV/Harbor',
      seasons: [
        TheaterSeason(
          number: 1,
          episodes: [
            TheaterEpisode(
              video: _video('TV/Harbor/Season 1/Harbor S01E01.mkv'),
              number: 1,
              title: 'Pilot',
            ),
          ],
        ),
        TheaterSeason(
          number: 0,
          episodes: [
            TheaterEpisode(
              video: _video('TV/Harbor/Specials/Harbor S00E01.mkv'),
              number: 1,
            ),
          ],
        ),
      ],
    ),
  ],
);

/// The Videos theater (#4709): Movies and TV tabs, a show's seasons and
/// episodes, and playing one in the video viewer.
void main() {
  late Theater theater;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppSettings.instance.refreshInterval.value = 15;
    theater = _theater;
  });

  Future<GoRouter> visit(WidgetTester tester, String location) async {
    TheaterController controller() {
      final c = TheaterController(
        loadTheater: () async => theater,
        listInProgress: ({int limit = 20}) async => const [],
      );
      addTearDown(c.dispose);
      return c;
    }

    final router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(
          path: '${AppRoutes.videos}/show',
          builder: (_, state) => VideosShowPage(
            relPath: state.uri.queryParameters['path'] ?? '',
            controller: controller(),
          ),
        ),
        ...tabbedRoutes(
          path: AppRoutes.videos,
          tabs: VideosTab.values,
          builder: (tab, onTabSelected) => VideosPage(
            tab: tab,
            onTabSelected: onTabSelected,
            controller: controller(),
          ),
        ),
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) => Text('viewer ${state.pathParameters['path']}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  String location(GoRouter router) => router.state.uri.toString();

  for (final (name, size) in [
    ('narrow', tap.narrowViewport),
    ('wide', tap.wideViewport),
  ]) {
    testWidgets('shows films, then shows, then a show\'s episodes ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      final router = await visit(tester, AppRoutes.videos);
      expect(location(router), '/videos/movies');
      expect(find.text('Heist'), findsOneWidget);
      expect(find.text('2019'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('TV'));
      await tester.pumpAndSettle();
      expect(location(router), '/videos/tv');
      expect(find.text('Harbor'), findsOneWidget);
      expect(find.text('2 seasons'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('theater_tile_TV/Harbor')));
      await tester.pumpAndSettle();
      expect(location(router), '/videos/show?path=TV%2FHarbor');
      expect(find.text('Season 1'), findsOneWidget);
      expect(find.text('Specials'), findsOneWidget);
      expect(find.text('1. Pilot'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.byKey(
          const ValueKey(
            'theater_episode_TV/Harbor/Season 1/Harbor S01E01.mkv',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('viewer TV/Harbor/Season 1/Harbor S01E01.mkv'),
        findsOneWidget,
      );
    });

    testWidgets('a theater with nothing in it says where videos go ($name)', (
      tester,
    ) async {
      tap.setViewport(tester, size);
      theater = const Theater();
      await visit(tester, AppRoutes.videosTab(VideosTab.movies));
      expect(find.text('No films yet'), findsOneWidget);
      expect(
        find.text('Films you put in a folder named Movies show up here.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('tapping a film plays it, coming back to Movies', (tester) async {
    final router = await visit(tester, AppRoutes.videosTab(VideosTab.movies));
    await tester.tap(
      find.byKey(const ValueKey('theater_tile_Movies/Heist (2019).mp4')),
    );
    await tester.pumpAndSettle();
    expect(
      location(router),
      '/view/Movies/Heist%20(2019).mp4?from=/videos/movies',
    );
  });

  // #5728: closing the film rebuilt the page at its top.
  for (final browserBack in [false, true]) {
    testWidgets('closing a film uncovers the same page, with how far it got '
        '(${browserBack ? "browser Back" : "close"})', (tester) async {
      tap.setViewport(tester, tap.narrowViewport);
      Theater films({PlaybackPosition state = const PlaybackPosition()}) =>
          Theater(
            movies: [
              for (var i = 10; i < 40; i++)
                TheaterMovie(
                  video: TheaterVideo(
                    relPath: 'Movies/$i.mp4',
                    name: '$i.mp4',
                    state: i == 30 ? state : const PlaybackPosition(),
                  ),
                  title: 'Film $i',
                ),
            ],
          );
      theater = films();
      final router = await visit(tester, AppRoutes.videos);
      final film = find.byKey(const ValueKey('theater_tile_Movies/30.mp4'));
      await tester.scrollUntilVisible(
        film,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      final before = tester.getTopLeft(film);

      await tester.tap(film);
      await tester.pumpAndSettle();
      expect(find.text('viewer Movies/30.mp4'), findsOneWidget);
      expect(router.canPop(), isTrue);
      theater = films(state: const PlaybackPosition(watched: true));

      await closeFile(tester, router, browserBack: browserBack);
      expect(location(router), '/videos/movies');
      expect(tester.getTopLeft(film), before);
      expect(
        tester
            .widgetList<TheaterGrid>(find.byType(TheaterGrid))
            .expand((grid) => grid.items)
            .firstWhere((item) => item.id == 'Movies/30.mp4')
            .watched,
        isTrue,
      );
    });
  }
}
