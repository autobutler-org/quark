import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/up_next_episode.dart';

/// #4711: the Quark's next episode, and how the up-next card names it.
void main() {
  test('reads the next episode, or null when nothing follows', () {
    final next = UpNextEpisode.fromResponse({
      'next': {
        'deviceSerial': 'USB1',
        'relPath': 'TV/Show/Season 2/01 - Return.mkv',
        'name': '01 - Return.mkv',
        'show': 'Show',
        'season': 2,
        'number': 1,
        'title': 'Return',
      },
    })!;
    expect(next.relPath, 'TV/Show/Season 2/01 - Return.mkv');
    expect(next.deviceSerial, 'USB1');
    expect(next.heading, 'Show · S2 · E1');
    expect(next.title, 'Return');
    expect(UpNextEpisode.fromResponse({'next': null}), null);
    expect(UpNextEpisode.fromResponse({}), null);
  });

  test('a special and an unnumbered episode read naturally', () {
    expect(
      const UpNextEpisode(
        relPath: 'a',
        name: 'a',
        show: 'Show',
        season: 0,
        number: 2,
      ).heading,
      'Show · Special 2',
    );
    expect(
      const UpNextEpisode(
        relPath: 'TV/Show/Bonus.mkv',
        name: 'Bonus.mkv',
        show: 'Show',
      ).heading,
      'Show · Bonus.mkv',
    );
  });
}
