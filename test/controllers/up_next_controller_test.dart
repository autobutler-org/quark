import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/up_next_controller.dart';
import 'package:quark/models/up_next_episode.dart';

/// #4711: the next episode counts down over the last ten seconds of a video,
/// plays once, and stays put once canceled.
void main() {
  const next = UpNextEpisode(
    relPath: 'TV/Show/Season 1/Show S01E03.mkv',
    name: 'Show S01E03.mkv',
    show: 'Show',
    season: 1,
    number: 3,
  );
  const minutes20 = Duration(minutes: 20);

  Future<UpNextController> loaded({UpNextEpisode? episode = next}) async {
    final upNext = UpNextController(
      relPath: 'TV/Show/Season 1/Show S01E02.mkv',
      serial: 'USB1',
      load: (relPath, {serial}) async {
        expect(relPath, 'TV/Show/Season 1/Show S01E02.mkv');
        expect(serial, 'USB1');
        return episode;
      },
    );
    await upNext.load();
    return upNext;
  }

  test('counts down only over the last ten seconds', () async {
    final upNext = await loaded();
    expect(upNext.countdownLeft(const Duration(minutes: 19), minutes20), null);
    expect(
      upNext.countdownLeft(const Duration(minutes: 19, seconds: 52), minutes20),
      const Duration(seconds: 8),
    );
    expect(upNext.countdownLeft(minutes20, minutes20), Duration.zero);
    // A position reported past the end is still zero left.
    expect(
      upNext.countdownLeft(minutes20 + const Duration(seconds: 1), minutes20),
      Duration.zero,
    );
  });

  test('a short clip never counts down', () async {
    final upNext = await loaded();
    expect(
      upNext.countdownLeft(
        const Duration(seconds: 25),
        const Duration(seconds: 30),
      ),
      null,
    );
    expect(upNext.countdownLeft(Duration.zero, Duration.zero), null);
  });

  test('claim gives the next episode once', () async {
    final upNext = await loaded();
    expect(upNext.claim(), same(next));
    expect(upNext.claim(), null);
    expect(upNext.countdownLeft(minutes20, minutes20), null);
  });

  test('cancel hides the countdown and plays nothing', () async {
    final upNext = await loaded();
    upNext.cancel();
    expect(upNext.isCanceled, isTrue);
    expect(upNext.countdownLeft(minutes20, minutes20), null);
    expect(upNext.claim(), null);
  });

  test('nothing next, or a failed load, offers nothing', () async {
    final none = await loaded(episode: null);
    expect(none.countdownLeft(minutes20, minutes20), null);
    expect(none.claim(), null);

    final failed = UpNextController(
      relPath: 'a.mkv',
      load: (_, {serial}) async => throw Exception('offline'),
    );
    await failed.load();
    expect(failed.next, null);
    expect(failed.claim(), null);
  });
}
