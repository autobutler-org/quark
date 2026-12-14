import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/play_history_reporter.dart';

/// #3284: the player records a play once per play when crossing 30s, or half
/// the track's duration when the track is shorter than 60s.
void main() {
  late List<(String?, String)> recorded;
  late PlayHistoryReporter reporter;

  setUp(() {
    recorded = [];
    reporter = PlayHistoryReporter(
      serial: 'USB1',
      relPath: 'Music/song.mp3',
      record: ({required serial, required relPath}) async {
        recorded.add((serial, relPath));
      },
    );
  });

  test('uses 30s threshold for tracks of 60s or more', () {
    const threeMinutes = Duration(minutes: 3);
    reporter.update(
      position: const Duration(seconds: 29),
      duration: threeMinutes,
      playing: true,
    );
    expect(recorded, isEmpty);

    reporter.update(
      position: const Duration(seconds: 30),
      duration: threeMinutes,
      playing: true,
    );
    expect(recorded, [('USB1', 'Music/song.mp3')]);

    // Seeking back and crossing again in the same play posts nothing more.
    reporter.update(
      position: const Duration(seconds: 10),
      duration: threeMinutes,
      playing: true,
    );
    reporter.update(
      position: const Duration(seconds: 45),
      duration: threeMinutes,
      playing: true,
    );
    expect(recorded, hasLength(1));
  });

  test('uses half duration for tracks shorter than 60s', () {
    const fortySeconds = Duration(seconds: 40);
    reporter.update(
      position: const Duration(seconds: 19),
      duration: fortySeconds,
      playing: true,
    );
    expect(recorded, isEmpty);

    reporter.update(
      position: const Duration(seconds: 20),
      duration: fortySeconds,
      playing: true,
    );
    expect(recorded, [('USB1', 'Music/song.mp3')]);
  });

  test('falls back to 30s when duration is unknown', () {
    reporter.update(
      position: const Duration(seconds: 29),
      duration: Duration.zero,
      playing: true,
    );
    expect(recorded, isEmpty);

    reporter.update(
      position: const Duration(seconds: 30),
      duration: Duration.zero,
      playing: true,
    );
    expect(recorded, hasLength(1));
  });

  test('does not record while paused until playback runs or completes', () {
    const fortySeconds = Duration(seconds: 40);
    reporter.update(
      position: const Duration(seconds: 25),
      duration: fortySeconds,
      playing: false,
    );
    expect(recorded, isEmpty);

    reporter.update(
      position: const Duration(seconds: 25),
      duration: fortySeconds,
      playing: true,
    );
    expect(recorded, hasLength(1));
  });

  test('records when a played track reaches completion at its end', () {
    const fortySeconds = Duration(seconds: 40);
    reporter.update(
      position: const Duration(seconds: 5),
      duration: fortySeconds,
      playing: true,
    );
    reporter.update(
      position: fortySeconds,
      duration: fortySeconds,
      playing: false,
      completed: true,
    );
    expect(recorded, [('USB1', 'Music/song.mp3')]);
  });

  test(
    'switchTo and reset clear per-play gate; stop ignores later updates',
    () {
      const oneMinute = Duration(minutes: 1);
      reporter.update(
        position: const Duration(seconds: 30),
        duration: oneMinute,
        playing: true,
      );
      expect(recorded, hasLength(1));

      reporter.switchTo(serial: null, relPath: 'Music/two.mp3');
      reporter.update(
        position: const Duration(seconds: 30),
        duration: oneMinute,
        playing: true,
      );
      expect(recorded, [('USB1', 'Music/song.mp3'), (null, 'Music/two.mp3')]);

      reporter.reset();
      reporter.update(
        position: const Duration(seconds: 30),
        duration: oneMinute,
        playing: true,
      );
      expect(recorded, hasLength(3));

      reporter.stop();
      reporter.switchTo(serial: null, relPath: 'Music/three.mp3');
      reporter.update(
        position: const Duration(seconds: 35),
        duration: oneMinute,
        playing: true,
      );
      expect(recorded, hasLength(3));
    },
  );

  test('a failed record call does not throw', () async {
    final failing = PlayHistoryReporter(
      serial: null,
      relPath: 'Music/song.mp3',
      record: ({required serial, required relPath}) =>
          Future.error(Exception('offline')),
    );
    failing.update(
      position: const Duration(seconds: 35),
      duration: const Duration(minutes: 2),
      playing: true,
    );
    await pumpEventQueue();
  });
}
