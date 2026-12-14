import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _seasons = [
  TheaterSeasonItem(
    number: 1,
    episodes: [
      TheaterEpisodeItem(
        id: 's1e1',
        name: 'Harbor S01E01.mkv',
        number: 1,
        title: 'Pilot',
        watched: true,
      ),
      TheaterEpisodeItem(
        id: 's1e2',
        name: 'Harbor S01E02.mkv',
        number: 2,
        progress: 20 / 40,
      ),
      TheaterEpisodeItem(id: 's1x', name: 'Harbor bloopers.mkv'),
    ],
  ),
  TheaterSeasonItem(
    number: 0,
    episodes: [
      TheaterEpisodeItem(
        id: 's0e1',
        name: 'Harbor S00E01.mkv',
        number: 1,
        title:
            'A special with a title so long that it can never fit on a '
            'phone in one line',
      ),
    ],
  ),
];

void main() {
  testBothViewports('lists each season and its episodes in order', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      TheaterSeasonList(seasons: _seasons, onOpen: (_) {}),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Season 1'), findsOneWidget);
    expect(find.text('1 of 3 watched'), findsOneWidget);
    expect(find.text('Specials'), findsOneWidget);
    expect(find.text('1. Pilot'), findsOneWidget);
    expect(find.text('Episode 2'), findsOneWidget);
    expect(find.text('Harbor bloopers.mkv'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.check), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final pilot = tester.getTopLeft(
      find.byKey(const ValueKey('theater_episode_s1e1')),
    );
    final second = tester.getTopLeft(
      find.byKey(const ValueKey('theater_episode_s1e2')),
    );
    expect(second.dy, greaterThan(pilot.dy));
  });

  testBothViewports('says so when the show has no episodes', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      TheaterSeasonList(seasons: const [], onOpen: (_) {}),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('No episodes here'), findsOneWidget);
  });

  testWidgets('shows the loader, then the error', (tester) async {
    await pumpAt(
      tester,
      TheaterSeasonList(seasons: _seasons, isLoading: true, onOpen: (_) {}),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(
      tester,
      TheaterSeasonList(
        seasons: _seasons,
        error: "Couldn't load the show.",
        onOpen: (_) {},
      ),
    );
    expect(find.text("Couldn't load the show."), findsOneWidget);
    expect(find.text('1. Pilot'), findsNothing);
  });

  testWidgets('tapping an episode opens it, with its frame drawn', (
    tester,
  ) async {
    final opened = <String>[];
    await pumpAt(
      tester,
      TheaterSeasonList(
        seasons: _seasons,
        thumbnailBuilder: (context, episode) => Text('frame ${episode.id}'),
        onOpen: (episode) => opened.add(episode.id),
      ),
    );
    expect(find.text('frame s1e2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('theater_episode_s1e2')));
    expect(opened, ['s1e2']);
  });
}
