import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/music_queue_sheet_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_queue_models.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/music_queue_shuffle.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Pure-Dart unit tests mirroring the behavior table in
/// `docs/design/music-queue-shuffle.md` (#3000): manual queue ordering,
/// source context, session history, undo, duplicate tracks, shuffle bag
/// invariants, repeat-all boundary guard, fewer-repeats weighting, album
/// shuffle, ReplayGain album transitions, repeat modes, and persistence
/// across restarts.
void main() {
  MusicTrack track(
    String name, {
    String serial = '',
    String artist = '',
    String albumArtist = '',
    String album = '',
    String albumKey = '',
    int trackNo = 0,
    int discNo = 0,
    int durationMs = 180000,
    bool hasCover = false,
  }) => MusicTrack(
    relPath: 'Music/$name.mp3',
    serial: serial,
    title: name,
    artist: artist,
    albumArtist: albumArtist,
    album: album,
    albumKey: albumKey,
    trackNo: trackNo,
    discNo: discNo,
    durationMs: durationMs,
    hasCover: hasCover,
  );

  List<String> titles(Iterable<MusicTrack> list) => [
    for (final t in list) t.title,
  ];

  late String owner;
  late DateTime clock;
  late PlayQueueController queue;

  setUp(() {
    owner = 'quark.test\nann-token';
    clock = DateTime.utc(2026, 6, 1, 12);
    queue = PlayQueueController(
      owner: () => owner,
      random: Random(42),
      persist: false,
      now: () => clock,
    );
  });

  group('manual queue & source context (T-01..T-10)', () {
    test(
      'T-01: playNext is LIFO, addToQueue is FIFO, both precede context',
      () {
        final [a, b, c, x, y, z] = [
          for (final n in ['A', 'B', 'C', 'X', 'Y', 'Z']) track(n),
        ];
        queue.playFrom([a, b, c], a);

        queue.playNext(x);
        queue.playNext(y);
        queue.addToQueue(z);

        expect(titles(queue.queued), ['Y', 'X', 'Z']);
        expect(queue.next(), y);
        expect(queue.next(), x);
        expect(queue.next(), z);
        expect(queue.next(), b);
        expect(queue.next(), c);
        expect(queue.next(), isNull);
      },
    );

    test('T-01b: playNext and addToQueue start immediately when idle', () {
      final a = track('A');
      queue.playNext(a);
      expect(queue.current, a);
      expect(queue.queued, isEmpty);

      queue.clear();
      final b = track('B');
      queue.addToQueue(b);
      expect(queue.current, b);
      expect(queue.queued, isEmpty);
    });

    test('T-02: playAllNext preserves album order ahead of existing queue', () {
      final [a, b, q1, alb1, alb2, alb3] = [
        track('A'),
        track('B'),
        track('Q1'),
        track('Alb1', albumKey: 'alb', trackNo: 1),
        track('Alb2', albumKey: 'alb', trackNo: 2),
        track('Alb3', albumKey: 'alb', trackNo: 3),
      ];
      queue.playFrom([a, b], a);
      queue.addToQueue(q1);

      var notifications = 0;
      queue.addListener(() => notifications++);
      queue.playAllNext([alb1, alb2, alb3], albumGroupId: 'g1');

      expect(notifications, 1, reason: 'atomic single notification');
      expect(titles(queue.queued), ['Alb1', 'Alb2', 'Alb3', 'Q1']);
      expect(
        queue.queuedEntries.take(3).map((e) => e.albumGroupId),
        everyElement('g1'),
      );
      expect(queue.queuedEntries.last.albumGroupId, isNull);
    });

    test('T-03: addAllToQueue appends album in order after existing queue', () {
      final [a, q1, alb1, alb2] = [
        track('A'),
        track('Q1'),
        track('Alb1', albumKey: 'alb', trackNo: 1),
        track('Alb2', albumKey: 'alb', trackNo: 2),
      ];
      queue.playFrom([a], a);
      queue.addToQueue(q1);

      var notifications = 0;
      queue.addListener(() => notifications++);
      queue.addAllToQueue([alb1, alb2], albumGroupId: 'g1');

      expect(notifications, 1);
      expect(titles(queue.queued), ['Q1', 'Alb1', 'Alb2']);
      expect(queue.queuedEntries[1].albumGroupId, 'g1');
      expect(queue.queuedEntries[2].albumGroupId, 'g1');
    });

    test(
      'T-04: new context preserves manual queue, sets source, logs history',
      () {
        final [a, q1, q2, b1, b2] = [
          for (final n in ['A', 'Q1', 'Q2', 'B1', 'B2']) track(n),
        ];
        const album1 = MusicQueueSource(
          kind: MusicQueueContextKind.album,
          title: 'Album 1',
          id: 'alb1',
        );
        const album2 = MusicQueueSource(
          kind: MusicQueueContextKind.album,
          title: 'Album 2',
          id: 'alb2',
        );

        queue.playFrom([a], a, source: album1);
        queue.addToQueue(q1);
        queue.addToQueue(q2);

        queue.playFrom([b1, b2], b1, startIndex: 0, source: album2);

        expect(queue.current, b1);
        expect(queue.source, album2);
        expect(queue.source?.upcomingHeading, 'Next from Album 2');
        expect(titles(queue.queued), ['Q1', 'Q2']);
        expect(titles(queue.recentHistory), ['A']);
      },
    );

    test('T-05: reorderQueued moves item and updates upNext immediately', () {
      final [a, q1, q2, q3] = [
        for (final n in ['A', 'Q1', 'Q2', 'Q3']) track(n),
      ];
      queue.playFrom([a], a);
      queue.addToQueue(q1);
      queue.addToQueue(q2);
      queue.addToQueue(q3);

      expect(queue.upNext, q1);

      var notifications = 0;
      queue.addListener(() => notifications++);
      queue.reorderQueued(2, 0);

      expect(titles(queue.queued), ['Q3', 'Q1', 'Q2']);
      expect(queue.upNext, q3);
      expect(notifications, 1);
    });

    test('T-06: promoteUpcomingToQueued moves item without duplicating it', () {
      final [a, b, c, d, q1] = [
        for (final n in ['A', 'B', 'C', 'D', 'Q1']) track(n),
      ];
      queue.playFrom([a, b, c, d], a);
      queue.addToQueue(q1);

      queue.promoteUpcomingToQueued(1, queuedIndex: 1);

      expect(titles(queue.queued), ['Q1', 'C']);
      expect(titles(queue.upcoming()), ['B', 'D']);
    });

    test(
      'T-07: jumpToQueued plays tapped track and undo restores exact state',
      () {
        final [a, q1, q2, q3] = [
          for (final n in ['A', 'Q1', 'Q2', 'Q3']) track(n),
        ];
        queue.playFrom([a], a);
        queue.addToQueue(q1);
        queue.addToQueue(q2);
        queue.addToQueue(q3);

        final jumped = queue.jumpToQueued(1);

        expect(jumped, q2);
        expect(queue.current, q2);
        expect(titles(queue.recentHistory), ['A']);
        expect(titles(queue.queued), ['Q3']);

        expect(queue.canUndo, isTrue);
        expect(queue.undo(), isTrue);
        expect(queue.current, a);
        expect(titles(queue.queued), ['Q1', 'Q2', 'Q3']);
        expect(queue.recentHistory, isEmpty);
      },
    );

    test('T-07b: jumpToUpcoming keeps manual queue and undo restores it', () {
      final [a, b, c, d, q1] = [
        for (final n in ['A', 'B', 'C', 'D', 'Q1']) track(n),
      ];
      queue.playFrom([a, b, c, d], a);
      queue.addToQueue(q1);

      final jumped = queue.jumpToUpcoming(1); // C

      expect(jumped, c);
      expect(queue.current, c);
      expect(titles(queue.queued), ['Q1']);
      expect(titles(queue.upcoming()), ['D']);
      expect(titles(queue.recentHistory), ['A']);

      expect(queue.undo(), isTrue);
      expect(queue.current, a);
      expect(titles(queue.upcoming()), ['B', 'C', 'D']);
    });

    test('T-08: clearQueue and undo keep current entryId uninterrupted', () {
      final [a, b, q1, q2] = [
        for (final n in ['A', 'B', 'Q1', 'Q2']) track(n),
      ];
      queue.playFrom([a, b], a);
      queue.addToQueue(q1);
      queue.addToQueue(q2);
      final beforeId = queue.currentEntry!.entryId;

      queue.clearQueue();
      expect(queue.queued, isEmpty);
      expect(queue.currentEntry!.entryId, beforeId);
      expect(queue.upNext, b);

      expect(queue.undo(), isTrue);
      expect(titles(queue.queued), ['Q1', 'Q2']);
      expect(queue.upNext, q1);
      expect(queue.currentEntry!.entryId, beforeId);
    });

    test('T-08b: undo ring buffer caps at 10 snapshots', () {
      final a = track('A');
      queue.playFrom([a], a);
      for (var i = 0; i < 15; i++) {
        queue.addToQueue(track('Q$i'));
      }

      var undone = 0;
      while (queue.undo()) {
        undone++;
      }
      expect(undone, PlayQueueController.undoLimit);
      expect(queue.queued.length, 5);
    });

    test(
      'T-09: duplicate tracks in playlist disambiguate by index and entryId',
      () {
        final dupA = track('A');
        final b = track('B');
        final c = track('C');
        final playlist = [dupA, b, dupA, c];

        queue.playFrom(
          playlist,
          playlist[2],
          startIndex: 2,
          source: const MusicQueueSource(
            kind: MusicQueueContextKind.playlist,
            title: 'Favorites',
            id: 'Favorites',
          ),
        );

        expect(queue.current, dupA);
        expect(titles(queue.upcoming()), ['C']);
        final firstId = queue.currentEntry!.entryId;

        queue.playNext(dupA);
        final queuedId = queue.queuedEntries.single.entryId;
        expect(queuedId, isNot(firstId));
      },
    );

    test(
      'T-10: save queue as playlist sends [current, ...queued, ...upcoming]',
      () async {
        final [a, b, c, q1] = [
          for (final n in ['A', 'B', 'C', 'Q1']) track(n),
        ];
        queue.playFrom([a, b, c], a);
        queue.addToQueue(q1);

        String? savedName;
        List<MusicPlaylistTrackRef>? savedTracks;
        final sheetController = MusicQueueSheetController(
          queue: queue,
          createPlaylist: (name, {tracks}) async {
            savedName = name;
            savedTracks = tracks;
            return MusicPlaylist(name: name, tracks: const []);
          },
        );
        addTearDown(sheetController.dispose);

        final result = await sheetController.saveAsPlaylist('Night Mix');

        expect(result.saved, isTrue);
        expect(result.error, isNull);
        expect(result.truncated, isFalse);
        expect(savedName, 'Night Mix');
        expect(savedTracks?.map((t) => t.relPath).toList(), [
          'Music/A.mp3',
          'Music/Q1.mp3',
          'Music/B.mp3',
          'Music/C.mp3',
        ]);
      },
    );

    test(
      'T-10b: save queue as playlist maps errors through Errors helper',
      () async {
        final a = track('A');
        queue.playFrom([a], a);

        final sheetController = MusicQueueSheetController(
          queue: queue,
          createPlaylist: (name, {tracks}) async {
            throw ApiException(409, 'create playlist');
          },
        );
        addTearDown(sheetController.dispose);

        final result = await sheetController.saveAsPlaylist('Night Mix');

        expect(result.saved, isFalse);
        expect(result.error, Errors.playlistNameTaken);
        expect(sheetController.error, Errors.playlistNameTaken);
      },
    );
  });

  group('session history & previous (T-11)', () {
    test(
      'T-11: previous walks back through manual queue and restores items',
      () {
        final [a, b, q1, q2] = [
          for (final n in ['A', 'B', 'Q1', 'Q2']) track(n),
        ];
        queue.playFrom([a, b], a);
        queue.addToQueue(q1);
        queue.addToQueue(q2);

        expect(queue.next(), q1);
        expect(queue.next(), q2);
        expect(queue.queued, isEmpty);

        // Step back from Q2 to Q1: Q2 returns to queued[0].
        expect(queue.previous(), q1);
        expect(titles(queue.queued), ['Q2']);

        // Step back from Q1 to A: Q1 returns ahead of Q2 in queued[0].
        expect(queue.previous(), a);
        expect(titles(queue.queued), ['Q1', 'Q2']);

        // Moving forward replays Q1, then Q2, then resumes context with B.
        expect(queue.next(), q1);
        expect(queue.next(), q2);
        expect(queue.next(), b);
      },
    );

    test(
      'T-11b: previous from context track steps back to earlier manual track',
      () {
        final [a, b, q1] = [
          for (final n in ['A', 'B', 'Q1']) track(n),
        ];
        queue.playFrom([a, b], a);
        queue.addToQueue(q1);

        expect(queue.next(), q1);
        expect(queue.next(), b);

        expect(queue.previous(), q1);
        expect(queue.next(), b);
      },
    );

    test('T-11c: history is capped at 200 entries in memory', () {
      final list = [for (var i = 0; i < 250; i++) track('T$i')];
      queue.playFrom(list, list.first);
      for (var i = 1; i < list.length; i++) {
        queue.next();
      }
      expect(queue.historyEntries.length, PlayQueueController.historyLimit);
      expect(queue.recentHistory.first.title, 'T248');
    });
  });

  group('shuffle semantics (T-13..T-19)', () {
    test('T-13: true shuffle bag plays every track once with zero repeats', () {
      final fifty = [for (var i = 0; i < 50; i++) track('S$i')];
      queue.playFrom(fifty, fifty[7]);
      queue.setShuffleMode(MusicQueueShuffleMode.trueShuffle);

      expect(queue.shuffle, isTrue);
      expect(queue.shuffleMode, MusicQueueShuffleMode.trueShuffle);
      expect(queue.current, fifty[7]);

      final played = [queue.current!];
      for (var i = 0; i < 49; i++) {
        final next = queue.next();
        expect(next, isNotNull);
        played.add(next!);
      }
      expect(queue.next(), isNull);
      expect(played.length, 50);
      expect(played.toSet(), fifty.toSet());
    });

    test('T-13b: artist spacing separates adjacent same-artist tracks', () {
      final tracks = [
        for (var i = 0; i < 18; i++)
          track(
            'T$i',
            albumArtist: 'Artist ${i % 3}',
            albumKey: 'Album ${i % 3}',
          ),
      ];
      final order = buildShuffledOrder(
        tracks: tracks,
        anchorIndex: 0,
        mode: MusicQueueShuffleMode.trueShuffle,
        random: Random(7),
      );
      expect(order.length, tracks.length);
      expect(order.toSet().length, tracks.length);
      expect(order.first, 0);

      // Count adjacent same-artist pairs after spacing.
      var adjacentSame = 0;
      for (var i = 1; i < order.length; i++) {
        if (tracks[order[i]].albumArtist == tracks[order[i - 1]].albumArtist) {
          adjacentSame++;
        }
      }
      expect(adjacentSame, lessThanOrEqualTo(1));
    });

    test('T-14: shuffle + repeat all deals fresh bag with boundary guard', () {
      final five = [
        for (var i = 0; i < 5; i++)
          track('T$i', albumArtist: 'Artist $i', albumKey: 'Album $i'),
      ];
      queue.playFrom(five, five[0]);
      queue.setShuffleMode(MusicQueueShuffleMode.trueShuffle);
      queue.cycleRepeat(); // all
      expect(queue.repeat, MusicRepeatMode.all);

      final pass1 = <MusicTrack>[queue.current!];
      for (var i = 0; i < 4; i++) {
        pass1.add(queue.next(ended: true)!);
      }
      final pass2 = <MusicTrack>[];
      for (var i = 0; i < 5; i++) {
        pass2.add(queue.next(ended: true)!);
      }

      expect(pass1.toSet(), five.toSet());
      expect(pass2.toSet(), five.toSet());
      expect(
        pass2.first,
        isNot(pass1.last),
        reason: 'boundary guard prevents immediate repeat across cycle wrap',
      );
      // Across multiple seeds, pass 2 should be freshly shuffled, not a fixed loop.
      var differedFromPass1 = false;
      for (var seed = 1; seed <= 10; seed++) {
        final q = PlayQueueController(
          owner: () => owner,
          random: Random(seed),
          persist: false,
        );
        q.playFrom(five, five[0]);
        q.setShuffleMode(MusicQueueShuffleMode.trueShuffle);
        q.cycleRepeat();
        final p1 = [
          q.current!,
          for (var i = 0; i < 4; i++) q.next(ended: true)!,
        ];
        final p2 = [for (var i = 0; i < 5; i++) q.next(ended: true)!];
        expect(p2.first, isNot(p1.last));
        if (titles(p1).join(',') != titles(p2).join(',')) {
          differedFromPass1 = true;
        }
      }
      expect(differedFromPass1, isTrue);
    });

    test(
      'T-15: shuffle + repeat all upNext matches next(ended: true) exactly',
      () {
        final five = [for (var i = 0; i < 5; i++) track('T$i')];
        queue.playFrom(five, five[0]);
        queue.setShuffleMode(MusicQueueShuffleMode.trueShuffle);
        queue.cycleRepeat(); // all

        // Move to the last track of pass 1.
        for (var i = 0; i < 4; i++) {
          queue.next(ended: true);
        }

        final prefetched = queue.upNext;
        final prefetchedAgain = queue.upNext;
        expect(prefetched, isNotNull);
        expect(prefetchedAgain, prefetched, reason: 'upNext is stable');

        final actual = queue.next(ended: true);
        expect(actual, prefetched);
      },
    );

    test(
      'T-16: fewer-repeats places recently played tracks later on average',
      () {
        final hundred = [for (var i = 0; i < 100; i++) track('T$i')];
        final oneHourAgo = clock.subtract(const Duration(hours: 1));
        final history = {
          for (var i = 0; i < 10; i++)
            musicTrackHistoryKey(hundred[i].serial, hundred[i].relPath):
                oneHourAgo,
        };

        var recentRankSum = 0.0;
        var unplayedRankSum = 0.0;
        const trials = 100;

        for (var trial = 0; trial < trials; trial++) {
          final order = shuffleIndices(
            List.generate(100, (i) => i),
            hundred,
            mode: MusicQueueShuffleMode.fewerRepeats,
            random: Random(1000 + trial),
            lastPlayedByTrack: history,
            now: clock,
            applySpacing: false,
          );
          expect(order.length, 100);
          expect(order.toSet().length, 100, reason: 'every track appears once');

          for (var pos = 0; pos < order.length; pos++) {
            if (order[pos] < 10) {
              recentRankSum += pos;
            } else {
              unplayedRankSum += pos;
            }
          }
        }

        final recentAvg = recentRankSum / (trials * 10);
        final unplayedAvg = unplayedRankSum / (trials * 90);
        expect(
          recentAvg,
          greaterThan(unplayedAvg + 15),
          reason: 'recently played tracks sink toward the back of the bag',
        );
      },
    );

    test(
      'T-17: turning shuffle off restores natural order anchored on current',
      () {
        final five = [
          for (final n in ['A', 'B', 'C', 'D', 'E']) track(n),
        ];
        queue.playFrom(five, five[2]); // C
        queue.toggleShuffle();
        expect(queue.shuffle, isTrue);
        expect(queue.current, five[2]);

        queue.toggleShuffle();
        expect(queue.shuffle, isFalse);
        expect(queue.current, five[2]);
        expect(titles(queue.upcoming()), ['D', 'E']);
      },
    );

    test(
      'T-18: remembered shuffle order puts unplayed before already-played',
      () {
        final five = [
          for (final n in ['A', 'B', 'C', 'D', 'E']) track(n),
        ];
        queue.playFrom(five, five[0]);
        queue.toggleShuffle();

        // Play 2 more tracks so 3 distinct tracks have been heard in this pass.
        final heard = <String>{queue.current!.title};
        heard.add(queue.next()!.title);
        heard.add(queue.next()!.title);
        final staying = queue.current!.title;
        final earlierHeard = heard.difference({staying});
        final unplayed = {'A', 'B', 'C', 'D', 'E'}.difference(heard);

        // Accidental Off -> On toggle while staying on current track.
        queue.toggleShuffle(); // off
        expect(queue.shuffle, isFalse);
        queue.toggleShuffle(); // back on
        expect(queue.shuffle, isTrue);
        expect(queue.current!.title, staying);

        final up = titles(queue.upcoming());
        expect(up.length, 4);
        expect(
          up.take(unplayed.length).toSet(),
          unplayed,
          reason: 'unplayed tracks come first before already-heard tracks',
        );
        expect(up.skip(unplayed.length).toSet(), earlierHeard);

        // Explicit reshuffle resets played memory for this context.
        queue.reshuffle();
        expect(queue.current!.title, staying);
        expect(queue.upcoming().length, 4);
      },
    );

    test('T-19: album shuffle keeps albums intact in disc/track order', () {
      final x1 = track('X1', albumKey: 'X', discNo: 1, trackNo: 1);
      final x2 = track('X2', albumKey: 'X', discNo: 1, trackNo: 2);
      final x3 = track('X3', albumKey: 'X', discNo: 1, trackNo: 3);
      final y1 = track('Y1', albumKey: 'Y', discNo: 1, trackNo: 1);
      final y2 = track('Y2', albumKey: 'Y', discNo: 1, trackNo: 2);
      final loose = track('Loose'); // empty albumKey -> 1-track unit

      // Pass intentionally unsorted order to verify internal (disc, track) sort.
      final library = [x3, y2, x1, loose, y1, x2];
      queue.playFrom(library, x1);
      queue.setShuffleMode(MusicQueueShuffleMode.album);

      final order = [
        queue.current!,
        for (var i = 0; i < library.length - 1; i++) queue.next()!,
      ];
      expect(order.length, library.length);
      expect(order.toSet(), library.toSet());

      // X1, X2, X3 must appear contiguously in order, and Y1, Y2 contiguously in order.
      final names = titles(order);
      final xStart = names.indexOf('X1');
      expect(names.sublist(xStart, xStart + 3), ['X1', 'X2', 'X3']);
      final yStart = names.indexOf('Y1');
      expect(names.sublist(yStart, yStart + 2), ['Y1', 'Y2']);

      // Re-check playingAlbum and isConsecutiveAlbumTransition on a fresh pass.
      queue.playFrom([x1, x2, x3, y1, y2], x1);
      queue.setShuffleMode(MusicQueueShuffleMode.album);
      expect(queue.playingAlbum, isTrue);
      final eX1 = queue.currentEntry!;
      final eX2 = queue.upNextEntry!;
      expect(queue.isConsecutiveAlbumTransition(eX1, eX2), isTrue);

      queue.next(); // X2
      expect(queue.playingAlbum, isTrue);
      queue.next(); // X3
      expect(queue.playingAlbum, isTrue);
      final eX3 = queue.currentEntry!;
      final eY1 = queue.upNextEntry!;
      expect(queue.isConsecutiveAlbumTransition(eX3, eY1), isFalse);
    });
  });

  group('album transitions & repeat modes (T-20..T-22)', () {
    test(
      'T-20: ReplayGain album contract holds for album-queued tracks only',
      () {
        final a = track('A');
        final x1 = track('X1', albumKey: 'X', trackNo: 1);
        final x2 = track('X2', albumKey: 'X', trackNo: 2);

        queue.playFrom([a], a);
        queue.addAllToQueue([x1, x2], albumGroupId: 'g1');
        queue.next(); // X1

        expect(queue.playingAlbum, isTrue);
        expect(
          queue.isConsecutiveAlbumTransition(
            queue.currentEntry,
            queue.upNextEntry,
          ),
          isTrue,
        );
        queue.next(); // X2
        expect(queue.playingAlbum, isTrue);

        // Individually queued tracks from the same album do NOT set playingAlbum.
        queue.playFrom([a], a);
        queue.addToQueue(x1);
        queue.addToQueue(x2);
        queue.next(); // X1
        expect(queue.playingAlbum, isFalse);
        expect(
          queue.isConsecutiveAlbumTransition(
            queue.currentEntry,
            queue.upNextEntry,
          ),
          isFalse,
        );
      },
    );

    test(
      'T-21: repeat one replays manual track on end; manual next advances and keeps repeat one',
      () {
        final [a, q1, q2] = [
          for (final n in ['A', 'Q1', 'Q2']) track(n),
        ];
        queue.playFrom([a], a);
        queue.addToQueue(q1);
        queue.addToQueue(q2);
        queue.next(); // Q1
        queue.cycleRepeat(); // all
        queue.cycleRepeat(); // one

        expect(queue.repeat, MusicRepeatMode.one);
        expect(queue.upNext, q1);
        expect(queue.next(ended: true), q1);
        expect(queue.next(ended: false), q2);
        expect(queue.repeat, MusicRepeatMode.one);
      },
    );

    test(
      'T-22: repeat all wraps source context and never loops manual queue',
      () {
        final [a, b, q1] = [
          for (final n in ['A', 'B', 'Q1']) track(n),
        ];
        queue.playFrom([a, b], a);
        queue.addToQueue(q1);
        queue.cycleRepeat(); // all

        final seq = [for (var i = 0; i < 5; i++) queue.next(ended: true)!];
        expect(titles(seq), ['Q1', 'B', 'A', 'B', 'A']);
      },
    );
  });

  group('persistence across restarts (T-24..T-25)', () {
    test(
      'T-24: v2 persists source, shuffle mode, history, resume position, and large library',
      () async {
        Map<String, dynamic>? savedState;
        Map<String, dynamic>? savedContext;

        PlayQueueController makeQueue({bool failFullContext = false}) =>
            PlayQueueController(
              owner: () => owner,
              random: Random(99),
              persist: true,
              loadStore: () async => (state: savedState, context: savedContext),
              saveStore: (state, {context, fallbackContext}) async {
                savedState = state.cast<String, dynamic>();
                if (context != null) {
                  savedContext = failFullContext && fallbackContext != null
                      ? fallbackContext.cast<String, dynamic>()
                      : context.cast<String, dynamic>();
                }
              },
              clearStore: () async {
                savedState = null;
                savedContext = null;
              },
            );

        final bigLibrary = [
          for (var i = 0; i < 2000; i++)
            track(
              'Song $i',
              albumKey: 'Alb ${i ~/ 10}',
              album: 'Album ${i ~/ 10}',
            ),
        ];
        final q = makeQueue();
        q.playFrom(
          bigLibrary,
          bigLibrary[5],
          startIndex: 5,
          source: const MusicQueueSource(
            kind: MusicQueueContextKind.library,
            title: 'All songs',
          ),
        );
        q.setShuffleMode(MusicQueueShuffleMode.trueShuffle);
        q.addToQueue(
          track('Q1', albumKey: 'G', trackNo: 1),
          albumGroupId: 'g1',
        );
        q.addToQueue(
          track('Q2', albumKey: 'G', trackNo: 2),
          albumGroupId: 'g1',
        );
        q.next(); // plays Q1, pushes Song 5 to history
        q.setResumePositionMs(102000);

        final expectedUpcoming = titles(q.upcoming(limit: 10));

        // Verify compact encoding was used (context tracks stored as Lists).
        expect(savedContext?['v'], 2);
        expect((savedContext?['tracks'] as List).first, isA<List>());

        final restarted = makeQueue();
        await restarted.restore();

        expect(restarted.current?.title, 'Q1');
        expect(restarted.resumePositionMs, 102000);
        expect(restarted.shuffleMode, MusicQueueShuffleMode.trueShuffle);
        expect(restarted.source?.title, 'All songs');
        expect(restarted.source?.kind, MusicQueueContextKind.library);
        expect(titles(restarted.queued), ['Q2']);
        expect(restarted.queuedEntries.single.albumGroupId, 'g1');
        expect(titles(restarted.recentHistory), ['Song 5']);
        expect(titles(restarted.upcoming(limit: 10)), expectedUpcoming);

        // Verify quota-safe fallback keeps current + manual queue + capped context.
        final fallbackQueue = makeQueue(failFullContext: true);
        fallbackQueue.playFrom(bigLibrary, bigLibrary[1000], startIndex: 1000);
        fallbackQueue.addToQueue(track('Survives'));
        final recovered = makeQueue();
        await recovered.restore();
        expect(recovered.current?.title, 'Song 1000');
        expect(titles(recovered.queued), ['Survives']);
        expect(
          recovered.upcoming(limit: 600).length,
          lessThanOrEqualTo(PlayQueueController.fallbackContextLimit),
        );
      },
    );

    test('T-24b: restores legacy v1 saved queue cleanly', () async {
      final a = track('A');
      final b = track('B');
      final q = PlayQueueController(
        owner: () => owner,
        random: Random(1),
        persist: true,
        loadStore: () async => (
          state: {
            'owner': PlayQueueController.ownerTagFor(owner),
            'position': 0,
            'fromQueue': false,
            'current': a.toJson(),
            'queued': [b.toJson()],
            'shuffle': true,
            'repeat': 'all',
          },
          context: {
            'owner': PlayQueueController.ownerTagFor(owner),
            'tracks': [a.toJson(), b.toJson()],
            'order': [0, 1],
          },
        ),
        saveStore: (_, {context, fallbackContext}) async {},
        clearStore: () async {},
      );

      await q.restore();
      expect(q.current?.title, 'A');
      expect(titles(q.queued), ['B']);
      expect(q.shuffleMode, MusicQueueShuffleMode.trueShuffle);
      expect(q.repeat, MusicRepeatMode.all);
    });

    test(
      'T-25: account switch wipes queue, history, shuffle, and persisted store',
      () async {
        var clears = 0;
        final q = PlayQueueController(
          owner: () => owner,
          random: Random(1),
          persist: true,
          loadStore: () async => (state: null, context: null),
          saveStore: (_, {context, fallbackContext}) async {},
          clearStore: () async => clears++,
        );
        q.playFrom([track('A'), track('B')], track('A'), startIndex: 0);
        q.next();
        q.setShuffleMode(MusicQueueShuffleMode.album);
        q.setResumePositionMs(45000);

        owner = 'quark.test\nbob-token';
        q.checkSignIn();

        expect(q.current, isNull);
        expect(q.queued, isEmpty);
        expect(q.recentHistory, isEmpty);
        expect(q.source, isNull);
        expect(q.shuffleMode, MusicQueueShuffleMode.off);
        expect(q.resumePositionMs, 0);
        expect(q.canUndo, isFalse);
        expect(clears, 1);
      },
    );
  });
}
