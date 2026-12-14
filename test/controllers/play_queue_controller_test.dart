import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #2983: the play queue's order, shuffle, repeat, the tracks queued by
/// hand, and that it belongs to one sign-in.
void main() {
  final tracks = [
    for (final name in ['a', 'b', 'c', 'd'])
      MusicTrack(relPath: 'Music/$name.mp3', title: name),
  ];
  final [a, b, c, d] = tracks;
  late String owner;
  late PlayQueueController queue;

  setUp(() {
    owner = 'quark.test\nann-token';
    queue = PlayQueueController(owner: () => owner, random: Random(1));
  });

  List<String> titles(Iterable<MusicTrack> list) => [
    for (final t in list) t.title,
  ];

  test('plays the context in order from the track picked', () {
    queue.playFrom(tracks, b);

    expect(queue.current, b);
    expect(titles(queue.upcoming()), ['c', 'd']);
    expect(queue.next(), c);
    expect(queue.next(), d);
    expect(queue.hasNext, isFalse);
    expect(queue.next(), isNull);
    expect(queue.current, d, reason: 'the end leaves the last track');
  });

  test('previous goes back, and stops at the start', () {
    queue.playFrom(tracks, b);

    expect(queue.previous(), a);
    expect(queue.previous(), isNull);
    expect(queue.current, a);
  });

  test('a track not in the list plays alone', () {
    const loose = MusicTrack(relPath: 'Downloads/x.mp3', title: 'x');
    queue.playFrom(tracks, loose);

    expect(queue.current, loose);
    expect(queue.upcoming(), isEmpty);
    expect(queue.hasNext, isFalse);
  });

  test('queued tracks play first, then the context goes on', () {
    queue.playFrom(tracks, a);
    queue.addToQueue(d);
    queue.playNext(c);

    expect(titles(queue.queued), ['c', 'd']);
    expect(queue.next(), c);
    expect(queue.next(), d);
    expect(queue.next(), b, reason: 'the context resumes after a');
    expect(queue.queued, isEmpty);
  });

  test('previous from a queued track returns to the context track', () {
    queue.playFrom(tracks, b);
    queue.addToQueue(d);
    queue.next();

    expect(queue.previous(), b);
    expect(queue.next(), c);
  });

  test('queued tracks survive a new context, and can be removed', () {
    queue.playFrom(tracks, a);
    queue.addToQueue(c);
    queue.addToQueue(d);
    queue.playFrom(tracks, b);
    queue.removeQueued(0);

    expect(titles(queue.queued), ['d']);
    queue.clearQueue();
    expect(queue.queued, isEmpty);
    expect(queue.next(), c);
  });

  test('repeat all wraps round both ways', () {
    queue.playFrom(tracks, d);
    queue.cycleRepeat();

    expect(queue.repeat, MusicRepeatMode.all);
    expect(queue.hasNext, isTrue);
    expect(titles(queue.upcoming()), ['a', 'b', 'c']);
    expect(queue.next(), a);
    expect(queue.previous(), d);
  });

  test('repeat one replays a track that ended, but next still skips', () {
    queue.playFrom(tracks, a);
    queue.cycleRepeat();
    queue.cycleRepeat();

    expect(queue.repeat, MusicRepeatMode.one);
    expect(queue.next(ended: true), a);
    expect(queue.next(), b);
    queue.cycleRepeat();
    expect(queue.repeat, MusicRepeatMode.off);
  });

  test('shuffle keeps the track playing first and plays every track once', () {
    final many = [
      for (var i = 0; i < 20; i++)
        MusicTrack(relPath: 'Music/$i.mp3', title: '$i'),
    ];
    queue.playFrom(many, many[5]);
    queue.toggleShuffle();

    expect(queue.shuffle, isTrue);
    expect(queue.current, many[5]);
    final played = [queue.current!];
    for (MusicTrack? t = queue.next(); t != null; t = queue.next()) {
      played.add(t);
    }
    expect(played.toSet(), many.toSet());
    expect(
      played.sublist(1),
      isNot([...many.sublist(0, 5), ...many.sublist(6)]),
      reason: 'shuffled, not in order',
    );

    queue.toggleShuffle();
    expect(queue.shuffle, isFalse);
    final at = many.indexOf(queue.current!);
    expect(queue.upcoming(), many.sublist(at + 1));
  });

  test('starting a context while shuffled puts the picked track first', () {
    queue.toggleShuffle();
    queue.playFrom(tracks, c);

    expect(queue.current, c);
    expect(queue.upcoming().toSet(), {a, b, d});
  });

  test('another sign-in drops the queue, shuffle and repeat', () {
    queue.playFrom(tracks, a);
    queue.addToQueue(d);
    queue.toggleShuffle();
    queue.cycleRepeat();

    owner = 'quark.test\nbob-token';

    expect(queue.current, isNull);
    expect(queue.queued, isEmpty);
    expect(queue.upcoming(), isEmpty);
    expect(queue.shuffle, isFalse);
    expect(queue.repeat, MusicRepeatMode.off);
    expect(queue.next(), isNull);
    expect(queue.isCurrent(a.relPath, a.serial), isFalse);

    owner = 'quark.test\nann-token';
    expect(queue.current, isNull, reason: 'signing back in starts afresh');
  });

  test('notifies listeners of every change', () {
    var changes = 0;
    queue.addListener(() => changes++);

    queue.playFrom(tracks, a);
    queue.addToQueue(b);
    queue.next();
    queue.toggleShuffle();
    queue.cycleRepeat();
    queue.clearQueue();

    expect(changes, 6);
  });
}
