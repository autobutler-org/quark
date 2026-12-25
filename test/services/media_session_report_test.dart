import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session_report.dart';

void main() {
  const track = MediaSessionItem(id: 'a.mp3', title: 'A');
  const other = MediaSessionItem(id: 'b.mp3', title: 'B');
  late DateTime now;
  late MediaSessionReporter reporter;

  MediaSessionChange take({
    MediaSessionItem t = track,
    bool playing = true,
    Duration position = Duration.zero,
    Duration duration = const Duration(minutes: 3),
    double speed = 1,
    bool skips = false,
  }) => reporter.take(
    item: t,
    playing: playing,
    position: position,
    duration: duration,
    speed: speed,
    skips: skips,
  );

  setUp(() {
    now = DateTime(2026, 12, 16);
    reporter = MediaSessionReporter(now: () => now);
  });

  test('the first report is all news', () {
    final change = take();
    expect(change.track, isTrue);
    expect(change.playing, isTrue);
    expect(change.duration, isTrue);
    expect(change.skips, isTrue);
    expect(change.moved, isTrue);
  });

  test('a position where playing would put it is no news', () {
    take();
    now = now.add(const Duration(seconds: 1));
    expect(take(position: const Duration(seconds: 1)).any, isFalse);
  });

  test('a position at speed is where playing would put it', () {
    take(speed: 2);
    now = now.add(const Duration(seconds: 2));
    expect(take(position: const Duration(seconds: 4), speed: 2).any, isFalse);
  });

  test('a jump is a seek', () {
    take();
    now = now.add(const Duration(seconds: 1));
    final change = take(position: const Duration(minutes: 1));
    expect(change.moved, isTrue);
    expect(change.track, isFalse);
    expect(change.playing, isFalse);
  });

  test('paused, the position should stay put', () {
    take(playing: false, position: const Duration(seconds: 5));
    now = now.add(const Duration(seconds: 10));
    expect(
      take(playing: false, position: const Duration(seconds: 5)).any,
      isFalse,
    );
  });

  test('play, pause, length, speed, skips and track are each news', () {
    take();
    expect(take(playing: false).playing, isTrue);
    expect(take(playing: false, duration: Duration.zero).duration, isTrue);
    expect(
      take(playing: false, duration: Duration.zero, speed: 1.5).moved,
      isTrue,
    );
    final skips = take(
      playing: false,
      duration: Duration.zero,
      speed: 1.5,
      skips: true,
    );
    expect(skips.skips, isTrue);
    expect(skips.moved, isFalse);
    expect(
      take(
        t: other,
        playing: false,
        duration: Duration.zero,
        speed: 1.5,
        skips: true,
      ).track,
      isTrue,
    );
  });

  test('after reset the next report is all news again', () {
    take();
    reporter.reset();
    expect(take().track, isTrue);
    expect(take().any, isFalse);
  });
}
