// cspell:ignore Efraimidis Spirakis

import 'dart:math';

import 'package:quark/models/music_track.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Pure-Dart shuffle algorithms for the music play queue (#3000): uniform
/// Fisher-Yates bags, lightweight artist spacing, Efraimidis-Spirakis
/// recency weighting ("Fewer repeats"), album-unit grouping, and
/// boundary-guarded next-cycle bags for Repeat all.

/// Lookup key matching a track in a play-history recency map.
String musicTrackHistoryKey(String serial, String relPath) =>
    '$serial\n$relPath';

/// Weight in `[0.1, 1.0]` for Efraimidis-Spirakis recency-weighted shuffle.
///
/// Unplayed tracks receive `1.0`; recently played tracks decay smoothly toward
/// `0.1` with a 7-day time constant so they sink toward the back of the bag
/// without ever being omitted.
double fewerRepeatsWeight({
  required DateTime? lastPlayedAt,
  required DateTime now,
}) {
  if (lastPlayedAt == null) return 1.0;
  final ageSeconds = max(0, now.difference(lastPlayedAt).inSeconds);
  final ageDays = ageSeconds / 86400.0;
  return 0.1 + 0.9 * (1.0 - exp(-ageDays / 7.0));
}

String _effectiveArtist(MusicTrack track) =>
    track.albumArtist.isNotEmpty ? track.albumArtist : track.artist;

/// Runs a single linear pass over [order] (from [startIndex] onward) to reduce
/// adjacent same-artist runs on multi-artist contexts (`N >= 10` and at least
/// 3 distinct non-empty artists). Never drops or duplicates an index.
List<int> applyArtistSpacing(
  List<int> order,
  List<MusicTrack> tracks, {
  int startIndex = 1,
  int window = 32,
}) {
  if (order.length < 10) return order;
  final distinctArtists = <String>{};
  for (final idx in order) {
    final artist = _effectiveArtist(tracks[idx]);
    if (artist.isNotEmpty) distinctArtists.add(artist);
    if (distinctArtists.length >= 3) break;
  }
  if (distinctArtists.length < 3) return order;

  final result = List<int>.of(order);
  final begin = startIndex < 1 ? 1 : startIndex;
  for (var i = begin; i < result.length; i++) {
    final prevArtist = _effectiveArtist(tracks[result[i - 1]]);
    final curArtist = _effectiveArtist(tracks[result[i]]);
    if (prevArtist.isEmpty || curArtist != prevArtist) continue;

    final nextArtist = i + 1 < result.length
        ? _effectiveArtist(tracks[result[i + 1]])
        : '';
    final limit = min(result.length - 1, i + window);
    var swapAt = -1;
    for (var j = i + 1; j <= limit; j++) {
      final candidateArtist = _effectiveArtist(tracks[result[j]]);
      if (candidateArtist != prevArtist &&
          (nextArtist.isEmpty || candidateArtist != nextArtist)) {
        swapAt = j;
        break;
      }
    }
    if (swapAt < 0) {
      for (var j = i + 1; j <= limit; j++) {
        if (_effectiveArtist(tracks[result[j]]) != prevArtist) {
          swapAt = j;
          break;
        }
      }
    }
    if (swapAt > i) {
      final tmp = result[i];
      result[i] = result[swapAt];
      result[swapAt] = tmp;
    }
  }
  return result;
}

/// Shuffles [indices] without replacement according to [mode]
/// (`trueShuffle` or `fewerRepeats`), optionally applying artist spacing.
List<int> shuffleIndices(
  List<int> indices,
  List<MusicTrack> tracks, {
  required MusicQueueShuffleMode mode,
  required Random random,
  Map<String, DateTime> lastPlayedByTrack = const {},
  DateTime? now,
  bool applySpacing = true,
}) {
  if (indices.length <= 1) return List<int>.of(indices);
  late List<int> ordered;
  if (mode == MusicQueueShuffleMode.fewerRepeats &&
      lastPlayedByTrack.isNotEmpty) {
    final clock = now ?? DateTime.now();
    // Efraimidis-Spirakis: sorting descending by log(u) / w is algebraically
    // identical to sorting descending by u^(1/w) without floating underflow.
    final keyed = <(int index, double key)>[];
    for (final idx in indices) {
      final t = tracks[idx];
      final last = lastPlayedByTrack[musicTrackHistoryKey(t.serial, t.relPath)];
      final weight = fewerRepeatsWeight(lastPlayedAt: last, now: clock);
      final u = max(1e-12, 1.0 - random.nextDouble());
      keyed.add((idx, log(u) / weight));
    }
    keyed.sort((a, b) => b.$2.compareTo(a.$2));
    ordered = [for (final item in keyed) item.$1];
  } else {
    ordered = List<int>.of(indices)..shuffle(random);
  }
  return applySpacing ? applyArtistSpacing(ordered, tracks) : ordered;
}

/// Groups [tracks] into album units for [MusicQueueShuffleMode.album].
///
/// Tracks with a non-empty `albumKey` share one unit sorted by
/// `(discNo, trackNo, relPath)`. Untagged loose tracks (`albumKey.isEmpty`)
/// become 1-track units so no song is silently omitted.
List<List<int>> groupAlbumUnits(List<MusicTrack> tracks) {
  final byAlbum = <String, List<int>>{};
  final units = <List<int>>[];
  for (var i = 0; i < tracks.length; i++) {
    final key = tracks[i].albumKey;
    if (key.isEmpty) {
      units.add([i]);
    } else {
      final list = byAlbum.putIfAbsent(key, () {
        final created = <int>[];
        units.add(created);
        return created;
      });
      list.add(i);
    }
  }
  for (final unit in units) {
    if (unit.length > 1) {
      unit.sort((a, b) {
        final ta = tracks[a];
        final tb = tracks[b];
        final disc = ta.discNo.compareTo(tb.discNo);
        if (disc != 0) return disc;
        final track = ta.trackNo.compareTo(tb.trackNo);
        if (track != 0) return track;
        return ta.relPath.compareTo(tb.relPath);
      });
    }
  }
  return units;
}

/// Builds a full play order over [tracks] anchored on [anchorIndex].
///
/// When [playedIndices] is non-empty (Option R1 remembered shuffle order),
/// unplayed tracks are shuffled ahead of already-played tracks so toggling
/// shuffle off and back on does not immediately repeat just-heard songs.
List<int> buildShuffledOrder({
  required List<MusicTrack> tracks,
  required int anchorIndex,
  required MusicQueueShuffleMode mode,
  required Random random,
  Set<int> playedIndices = const {},
  Map<String, DateTime> lastPlayedByTrack = const {},
  DateTime? now,
}) {
  if (tracks.isEmpty) return const [];
  final anchor = anchorIndex.clamp(0, tracks.length - 1);
  if (mode == MusicQueueShuffleMode.off) {
    return List<int>.generate(tracks.length, (i) => i);
  }

  if (mode == MusicQueueShuffleMode.album) {
    return _buildAlbumShuffledOrder(
      tracks: tracks,
      anchor: anchor,
      random: random,
      playedIndices: playedIndices,
    );
  }

  final unplayed = <int>[];
  final played = <int>[];
  for (var i = 0; i < tracks.length; i++) {
    if (i == anchor) continue;
    if (playedIndices.contains(i)) {
      played.add(i);
    } else {
      unplayed.add(i);
    }
  }

  final shuffledUnplayed = shuffleIndices(
    unplayed,
    tracks,
    mode: mode,
    random: random,
    lastPlayedByTrack: lastPlayedByTrack,
    now: now,
    applySpacing: false,
  );
  final shuffledPlayed = shuffleIndices(
    played,
    tracks,
    mode: mode,
    random: random,
    lastPlayedByTrack: lastPlayedByTrack,
    now: now,
    applySpacing: false,
  );

  // Space artists within the unplayed prefix (anchored on [anchor]) and within
  // the played tail separately so already-played tracks never jump ahead of
  // unplayed tracks.
  final spacedPrefix = applyArtistSpacing(
    [anchor, ...shuffledUnplayed],
    tracks,
    startIndex: 1,
  );
  final spacedTail = applyArtistSpacing(shuffledPlayed, tracks, startIndex: 1);
  return [...spacedPrefix, ...spacedTail];
}

List<int> _buildAlbumShuffledOrder({
  required List<MusicTrack> tracks,
  required int anchor,
  required Random random,
  required Set<int> playedIndices,
}) {
  final units = groupAlbumUnits(tracks);
  List<int>? anchorUnit;
  final unplayedUnits = <List<int>>[];
  final playedUnits = <List<int>>[];
  for (final unit in units) {
    if (unit.contains(anchor)) {
      anchorUnit = unit;
    } else if (unit.any(playedIndices.contains)) {
      playedUnits.add(unit);
    } else {
      unplayedUnits.add(unit);
    }
  }
  unplayedUnits.shuffle(random);
  playedUnits.shuffle(random);

  final result = <int>[];
  final earlierInAnchor = <int>[];
  if (anchorUnit != null) {
    final pos = anchorUnit.indexOf(anchor);
    result.addAll(anchorUnit.sublist(pos));
    earlierInAnchor.addAll(anchorUnit.sublist(0, pos));
  } else {
    result.add(anchor);
  }
  for (final unit in unplayedUnits) {
    result.addAll(unit);
  }
  for (final unit in playedUnits) {
    result.addAll(unit);
  }
  result.addAll(earlierInAnchor);
  return result;
}

/// Deals a fresh boundary-guarded shuffled bag for the next Repeat all cycle.
///
/// Guarantees for `N >= 2` that the first track of the new pass differs from
/// [previousLastIndex], and for `N >= 4` with multiple artists/albums prefers
/// a different artist and album at the boundary.
List<int> buildNextCycleOrder({
  required List<MusicTrack> tracks,
  required int previousLastIndex,
  required MusicQueueShuffleMode mode,
  required Random random,
  Map<String, DateTime> lastPlayedByTrack = const {},
  DateTime? now,
}) {
  if (tracks.length <= 1) {
    return List<int>.generate(tracks.length, (i) => i);
  }
  final prevIdx = previousLastIndex.clamp(0, tracks.length - 1);
  final prevTrack = tracks[prevIdx];
  final prevArtist = _effectiveArtist(prevTrack);
  final prevAlbum = prevTrack.albumKey;

  if (mode == MusicQueueShuffleMode.album) {
    final units = groupAlbumUnits(tracks)..shuffle(random);
    if (units.length >= 2 && units.first.contains(prevIdx)) {
      var swapAt = -1;
      for (var i = 1; i < units.length; i++) {
        if (prevArtist.isNotEmpty &&
            _effectiveArtist(tracks[units[i].first]) != prevArtist) {
          swapAt = i;
          break;
        }
      }
      if (swapAt < 0) swapAt = 1;
      final tmp = units[0];
      units[0] = units[swapAt];
      units[swapAt] = tmp;
    }
    return [for (final unit in units) ...unit];
  }

  final all = List<int>.generate(tracks.length, (i) => i);
  final result = List<int>.of(
    shuffleIndices(
      all,
      tracks,
      mode: mode,
      random: random,
      lastPlayedByTrack: lastPlayedByTrack,
      now: now,
    ),
  );

  bool clashesBoundary(int idx) {
    if (idx == prevIdx) return true;
    if (tracks.length < 4) return false;
    final t = tracks[idx];
    if (prevArtist.isNotEmpty && _effectiveArtist(t) == prevArtist) return true;
    if (prevAlbum.isNotEmpty && t.albumKey == prevAlbum) return true;
    return false;
  }

  if (clashesBoundary(result.first)) {
    var swapAt = -1;
    // Best choice: different track, artist, and album.
    for (var i = 1; i < result.length; i++) {
      if (!clashesBoundary(result[i])) {
        swapAt = i;
        break;
      }
    }
    // Fallback: different artist (still != prevIdx).
    if (swapAt < 0 && prevArtist.isNotEmpty) {
      for (var i = 1; i < result.length; i++) {
        if (result[i] != prevIdx &&
            _effectiveArtist(tracks[result[i]]) != prevArtist) {
          swapAt = i;
          break;
        }
      }
    }
    // Hard guarantee for N >= 2: never repeat prevIdx first.
    if (swapAt < 0 && result.first == prevIdx) {
      for (var i = 1; i < result.length; i++) {
        if (result[i] != prevIdx) {
          swapAt = i;
          break;
        }
      }
    }
    if (swapAt > 0) {
      final tmp = result[0];
      result[0] = result[swapAt];
      result[swapAt] = tmp;
    }
  }

  return result;
}
