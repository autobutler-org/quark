import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/now_playing_reporter.dart';

/// #4720: the reporter sends what the Quark needs to keep a photo frame's
/// now-playing view right, and no more.
void main() {
  late DateTime clock;
  late List<(int, bool)> reports;
  late int clears;
  late NowPlayingReporter reporter;

  setUp(() {
    clock = DateTime(2026, 12, 14, 9);
    reports = [];
    clears = 0;
    reporter = NowPlayingReporter(
      serial: null,
      relPath: 'Music/song.mp3',
      now: () => clock,
      report:
          ({
            required serial,
            required relPath,
            required positionMs,
            required durationMs,
            required paused,
          }) async => reports.add((positionMs, paused)),
      clear: () async => clears++,
    );
  });

  void at(int seconds, {required bool playing}) {
    clock = DateTime(2026, 12, 14, 9).add(Duration(seconds: seconds));
    reporter.update(
      position: Duration(seconds: seconds),
      duration: const Duration(minutes: 3),
      playing: playing,
    );
  }

  test('reports a start, a heartbeat while playing, and a pause', () {
    at(0, playing: true);
    at(5, playing: true);
    at(14, playing: true);
    expect(reports, [(0, false)]);

    at(15, playing: true);
    expect(reports.last, (15000, false));

    at(16, playing: false);
    expect(reports.last, (16000, true));

    clock = clock.add(const Duration(minutes: 5));
    reporter.update(
      position: const Duration(seconds: 16),
      duration: const Duration(minutes: 3),
      playing: false,
    );
    expect(reports, hasLength(3), reason: 'a paused track needs no heartbeat');
  });

  test('reports a seek at once', () {
    at(0, playing: true);
    clock = clock.add(const Duration(seconds: 2));
    reporter.update(
      position: const Duration(seconds: 90),
      duration: const Duration(minutes: 3),
      playing: true,
    );
    expect(reports.last, (90000, false));
  });

  test('switching tracks reports the new one at once, without a clear', () {
    final paths = <(String?, String)>[];
    reporter = NowPlayingReporter(
      serial: null,
      relPath: 'Music/one.mp3',
      now: () => clock,
      report:
          ({
            required serial,
            required relPath,
            required positionMs,
            required durationMs,
            required paused,
          }) async => paths.add((serial, relPath)),
      clear: () async => clears++,
    );
    at(0, playing: true);
    at(5, playing: true);
    reporter.switchTo(serial: 'usb1', relPath: 'Music/two.mp3');
    // Within the heartbeat, at the position the last report predicts: only
    // the new track makes this one go out.
    at(6, playing: true);

    expect(paths, [(null, 'Music/one.mp3'), ('usb1', 'Music/two.mp3')]);
    expect(clears, 0);
  });

  test('clears once on stop, and only after a report', () async {
    await reporter.stop();
    expect(clears, 0);

    reporter = NowPlayingReporter(
      serial: null,
      relPath: 'Music/song.mp3',
      now: () => clock,
      report:
          ({
            required serial,
            required relPath,
            required positionMs,
            required durationMs,
            required paused,
          }) async {},
      clear: () async => clears++,
    );
    at(0, playing: true);
    await reporter.stop();
    await reporter.stop();
    at(30, playing: true);
    expect(clears, 1);
  });

  test('a failed report does not throw', () async {
    reporter = NowPlayingReporter(
      serial: null,
      relPath: 'Music/song.mp3',
      report:
          ({
            required serial,
            required relPath,
            required positionMs,
            required durationMs,
            required paused,
          }) => Future.error(Exception('offline')),
      clear: () => Future.error(Exception('offline')),
    );
    reporter.update(
      position: Duration.zero,
      duration: Duration.zero,
      playing: true,
    );
    await reporter.stop();
  });
}
