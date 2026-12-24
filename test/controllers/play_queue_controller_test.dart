import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/play_queue_store.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test('a renamed file moves everywhere it sits in the queue (#4930)', () {
    queue.playFrom(tracks, b);
    queue.addToQueue(c);

    queue.renamed(serial: '', relPath: c.relPath, newRelPath: 'Music/z.mp3');

    expect(queue.queued.single.relPath, 'Music/z.mp3');
    expect(queue.upcoming().first.relPath, 'Music/z.mp3');
    expect(queue.current, b, reason: 'the track playing was not renamed');

    queue.renamed(serial: '', relPath: b.relPath, newRelPath: 'Music/y.mp3');

    expect(queue.current?.relPath, 'Music/y.mp3');
    expect(
      queue.current?.title,
      'y',
      reason: "a title that was the file's name without its extension follows",
    );
  });

  test('a title that was the file name follows the rename', () {
    const memo = MusicTrack(relPath: 'Memos/memo.m4a', title: 'memo.m4a');
    queue.playOne(memo);

    queue.renamed(
      serial: '',
      relPath: memo.relPath,
      newRelPath: 'Memos/groceries.m4a',
    );

    expect(queue.current?.title, 'groceries.m4a');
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

  test(
    'previous from a queued track returns to the context track and restores it to queue (#3000 T-11)',
    () {
      queue.playFrom(tracks, b);
      queue.addToQueue(d);
      queue.next();

      expect(queue.previous(), b);
      expect(queue.next(), d);
      expect(queue.next(), c);
    },
  );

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

  test('upNext is what a track ending moves on to, without moving (#4804)', () {
    expect(queue.upNext, isNull, reason: 'nothing queued');
    queue.playFrom(tracks, c);
    expect(queue.upNext, d);
    expect(queue.current, c);

    queue.playNext(a);
    expect(queue.upNext, a, reason: 'a track queued by hand comes first');
    expect(queue.next(ended: true), a);
    expect(queue.upNext, d, reason: 'then the context goes on');
    queue.next(ended: true);
    expect(queue.upNext, isNull, reason: 'the end of the context');

    queue.cycleRepeat();
    expect(queue.repeat, MusicRepeatMode.all);
    expect(queue.upNext, a, reason: 'repeat all wraps round');
    expect(queue.next(ended: true), a);

    queue.cycleRepeat();
    expect(queue.repeat, MusicRepeatMode.one);
    expect(queue.upNext, a, reason: 'repeat one plays it again');
    expect(queue.next(ended: true), a);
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

  test('knows when a track plays as part of its album (#4765)', () {
    MusicTrack on(String name, String album) =>
        MusicTrack(relPath: 'Music/$name.mp3', title: name, albumKey: album);
    final [x1, x2, y1] = [on('x1', 'X'), on('x2', 'X'), on('y1', 'Y')];

    queue.playFrom([x1, x2, y1], x1);
    expect(queue.playingAlbum, isTrue, reason: 'the next track is its album');
    queue.next();
    expect(queue.playingAlbum, isTrue, reason: 'the track before is');
    queue.next();
    expect(queue.playingAlbum, isFalse, reason: 'Y has one track here');

    queue.playFrom([x1, x2], x1);
    queue.addToQueue(x2);
    queue.next();
    expect(queue.playingAlbum, isFalse, reason: 'queued by hand');

    queue.playFrom([x1, x2], x1);
    queue.toggleShuffle();
    expect(queue.playingAlbum, isFalse, reason: 'shuffled');

    queue.playFrom(tracks, a);
    expect(queue.playingAlbum, isFalse, reason: 'untagged tracks');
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

  // #4764: the queue is saved on this device for the account it belongs to,
  // and for nobody else.
  group('saved on this device', () {
    late PlayQueueController saved;

    PlayQueueController reopen() => PlayQueueController(
      owner: () => owner,
      random: Random(1),
      persist: true,
    );

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      saved = reopen();
    });

    Future<Map<String, Object>> stored() async {
      await pumpEventQueue();
      final prefs = await SharedPreferences.getInstance();
      return {
        for (final key in [PlayQueueStore.stateKey, PlayQueueStore.contextKey])
          key: ?prefs.getString(key),
      };
    }

    test('comes back after a restart, where it was', () async {
      saved.playFrom(tracks, b);
      saved.next();
      saved.addToQueue(a);
      saved.cycleRepeat();
      await stored();

      final restarted = reopen();
      await restarted.restore();

      expect(restarted.current?.title, 'c');
      expect(titles(restarted.queued), ['a']);
      expect(restarted.repeat, MusicRepeatMode.all);
      expect(titles(restarted.upcoming()), ['d', 'a', 'b']);
      expect(restarted.next()?.title, 'a');
      expect(restarted.next()?.title, 'd');
    });

    test('a shuffled queue comes back in the same order', () async {
      saved.playFrom(tracks, a);
      saved.toggleShuffle();
      final order = titles(saved.upcoming());
      await stored();

      final restarted = reopen();
      await restarted.restore();

      expect(restarted.shuffle, isTrue);
      expect(titles(restarted.upcoming()), order);
    });

    test('keeps a hash of the sign-in, never the session token', () async {
      saved.playFrom(tracks, a);

      final values = (await stored()).values.join();
      expect(values, isNot(contains('ann-token')));
      expect(values, contains('Music/a.mp3'));
    });

    test('another sign-in does not get it, and it is deleted', () async {
      saved.playFrom(tracks, a);
      await stored();

      owner = 'quark.test\nbob-token';
      final bob = reopen();
      await bob.restore();

      expect(bob.current, isNull);
      expect(await stored(), isEmpty);
    });

    test('signing out while the app runs deletes it at once', () async {
      saved.playFrom(tracks, a);
      await stored();
      var changes = 0;
      saved.addListener(() => changes++);

      owner = 'quark.test\nnull';
      saved.checkSignIn();

      expect(changes, 1);
      expect(saved.current, isNull);
      expect(await stored(), isEmpty);
    });

    test('clearing it saves an empty queue', () async {
      saved.playFrom(tracks, a);
      saved.addToQueue(b);
      saved.clear();
      await stored();

      final restarted = reopen();
      await restarted.restore();

      expect(restarted.current, isNull);
      expect(restarted.queued, isEmpty);
    });

    test('an unreadable saved queue is none', () async {
      SharedPreferences.setMockInitialValues({
        PlayQueueStore.stateKey: '{not json',
        PlayQueueStore.contextKey: '[]',
      });

      final restarted = reopen();
      await restarted.restore();

      expect(restarted.current, isNull);
      expect(await stored(), isEmpty);
    });

    test('does not replace a queue started before it was read', () async {
      saved.playFrom(tracks, a);
      await stored();

      final restarted = reopen();
      restarted.playOne(d);
      await restarted.restore();

      expect(restarted.current, d);
    });
  });
}
