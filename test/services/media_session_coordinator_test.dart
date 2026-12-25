import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_coordinator.dart';

void main() {
  const song = MediaSessionItem(id: 'song', title: 'Song');
  const book = MediaSessionItem(id: 'book', title: 'Book');

  late _SystemSession system;
  late MediaSession music;
  late MediaSession readAloud;
  late List<String> presses;

  MediaSessionActions actions(String who) => MediaSessionActions(
    play: () => presses.add('$who play'),
    pause: () => presses.add('$who pause'),
    next: () {},
    previous: () {},
    seekTo: (_) {},
    seekBackward: () {},
    seekForward: () {},
    seekBackwardBy: const Duration(seconds: 15),
    seekForwardBy: const Duration(seconds: 30),
  );

  void report(MediaSession session, MediaSessionItem item, bool playing) =>
      session.update(
        item: item,
        playing: playing,
        position: Duration.zero,
        duration: Duration.zero,
      );

  setUp(() {
    presses = [];
    system = _SystemSession();
    final coordinator = MediaSessionCoordinator(system);
    music = coordinator.join()..bind(actions('music'));
    readAloud = coordinator.join()..bind(actions('book'));
  });

  test('the first to report holds the controls, even paused', () {
    report(music, song, false);
    expect(system.item, song);
    expect(system.playing, isFalse);
    system.actions!.play();
    expect(presses, ['music play']);
  });

  test('whoever starts playing takes the controls', () {
    report(music, song, true);
    report(music, song, false);
    report(readAloud, book, true);
    expect(system.item, book);
    expect(system.playing, isTrue);
    system.actions!.pause();
    expect(presses, ['book pause']);
  });

  test('a paused report from the other one changes nothing', () {
    report(readAloud, book, true);
    report(music, song, false);
    expect(system.item, book);
    system.actions!.pause();
    expect(presses, ['book pause']);
  });

  test('a last tick from the one being paused does not take them back', () {
    report(music, song, true);
    report(readAloud, book, true);
    report(music, song, true);
    report(music, song, false);
    expect(system.item, book);
    expect(system.playing, isTrue);
  });

  test('the controls go back when the holder clears', () {
    report(music, song, true);
    report(music, song, false);
    report(readAloud, book, true);
    readAloud.clear();
    expect(system.cleared, isFalse);
    expect(system.item, song);
    expect(system.playing, isFalse);
    system.actions!.play();
    expect(presses, ['music play']);
  });

  test('clearing takes the system down once nothing is loaded', () {
    report(music, song, true);
    report(readAloud, book, true);
    music.clear();
    expect(system.item, book);
    expect(system.cleared, isFalse);
    readAloud.clear();
    expect(system.cleared, isTrue);
    expect(system.item, isNull);
  });

  test('a holder that binds again rebinds the system', () {
    report(music, song, true);
    music.bind(actions('music again'));
    readAloud.bind(actions('book again'));
    system.actions!.play();
    expect(presses, ['music again play']);
  });
}

/// Records what the coordinator tells the platform's session.
class _SystemSession implements MediaSession {
  MediaSessionActions? actions;
  MediaSessionItem? item;
  bool playing = false;
  bool cleared = false;

  @override
  void bind(MediaSessionActions actions) => this.actions = actions;

  @override
  void update({
    required MediaSessionItem item,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) {
    this.item = item;
    this.playing = playing;
    cleared = false;
  }

  @override
  void clear() {
    item = null;
    playing = false;
    cleared = true;
  }
}
