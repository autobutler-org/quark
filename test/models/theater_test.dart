import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/theater.dart';

/// The theater as `/api/v1/playback/theater` sends it (#4709).
void main() {
  test('reads films, shows, seasons and episodes with their state', () {
    final theater = Theater.fromJson({
      'libraries': [
        {'kind': 'movies', 'deviceSerial': '', 'relPath': 'Movies'},
      ],
      'movies': [
        {
          'deviceSerial': '',
          'relPath': 'Movies/Heist (2019)/heist.mkv',
          'name': 'heist.mkv',
          'state': {
            'positionMs': 60000,
            'durationMs': 120000,
            'watched': false,
          },
          'title': 'Heist',
          'year': 2019,
          'posterRelPath': 'Movies/Heist (2019)/poster.jpg',
        },
      ],
      'shows': [
        {
          'title': 'Harbor',
          'deviceSerial': 'USB1',
          'relPath': 'TV/Harbor',
          'seasons': [
            {
              'number': 1,
              'episodes': [
                {
                  'deviceSerial': 'USB1',
                  'relPath': 'TV/Harbor/Season 1/Harbor S01E01.mkv',
                  'name': 'Harbor S01E01.mkv',
                  'state': {'positionMs': 0, 'durationMs': 0, 'watched': true},
                  'number': 1,
                  'title': 'Pilot',
                },
              ],
            },
          ],
        },
      ],
    });

    final heist = theater.movies.single;
    expect(heist.title, 'Heist');
    expect(heist.year, 2019);
    expect(heist.posterRelPath, 'Movies/Heist (2019)/poster.jpg');
    expect(heist.video.id, 'Movies/Heist (2019)/heist.mkv');
    expect(heist.video.state.position, const Duration(minutes: 1));

    final harbor = theater.shows.single;
    expect(harbor.posterRelPath, '');
    final pilot = harbor.episodes.single;
    expect(pilot.number, 1);
    expect(pilot.title, 'Pilot');
    expect(pilot.video.state.watched, isTrue);
    expect(pilot.video.id, 'USB1:TV/Harbor/Season 1/Harbor S01E01.mkv');
  });

  test('an empty answer is an empty theater', () {
    final theater = Theater.fromJson(const {});
    expect(theater.movies, isEmpty);
    expect(theater.shows, isEmpty);
  });
}
