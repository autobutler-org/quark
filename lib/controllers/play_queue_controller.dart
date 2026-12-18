import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/play_queue_store.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The music player's play queue (#2983): what plays now, and what plays
/// after it.
///
/// A queue has two parts. The context is the list a track was started from,
/// such as an album or the Songs tab, played in order or shuffled. The
/// queued tracks are the ones added by hand with "Play next" or "Add to
/// queue"; they play before the rest of the context and survive starting
/// a new one. [next] and [previous] move through both, honoring [shuffle]
/// and [repeat].
///
/// The queue lives on this device: nothing about it goes to the Quark but
/// the track playing, which the player reports (#4720). Every change is
/// saved through [PlayQueueStore] and [restore] reads it back when the app
/// starts again (#4764). It belongs to one account. Every read and change
/// first checks the Quark and the session it was made under, and a
/// queue made under another sign-in is dropped, shuffle and repeat with it,
/// and its saved copy deleted, so one person's queue never plays for the
/// next. The saved copy carries only a hash of that sign-in, never the
/// session token, and is read back only under the same one.
class PlayQueueController extends ChangeNotifier {
  /// Creates an empty queue. [owner] names the account the app is signed in
  /// as, [random] shuffles, and [persist] says whether the queue is saved on
  /// this device; a test passes its own of each.
  PlayQueueController({String Function()? owner, Random? random, bool? persist})
    : _ownerOf = owner ?? _signedIn,
      _random = random ?? Random(),
      _persist = persist ?? owner == null;

  /// The app's one queue, shared by the music pages and the player.
  static final instance = PlayQueueController();

  /// How many context tracks [upcoming] lists by default.
  static const upcomingLimit = 50;

  static String _signedIn() {
    final settings = AppSettings.instance;
    return '${settings.activeHost}\n${settings.sessionToken}';
  }

  final String Function() _ownerOf;
  final Random _random;
  final bool _persist;

  String? _owner;
  List<MusicTrack> _context = const [];

  /// The context's indexes in play order: in order, or shuffled.
  List<int> _order = const [];

  /// Where in [_order] the context has got to.
  int _position = 0;
  final List<MusicTrack> _queued = [];
  MusicTrack? _current;

  /// Whether [_current] came from [_queued] rather than the context.
  bool _fromQueue = false;
  bool _shuffle = false;
  MusicRepeatMode _repeat = MusicRepeatMode.off;

  /// Drops everything, the saved copy too, when the app is now signed in as
  /// someone else, and says whether it did.
  bool _checkOwner() {
    final owner = _ownerOf();
    if (owner == _owner) return false;
    final had = _owner != null;
    _owner = owner;
    _reset();
    if (had && _persist) unawaited(PlayQueueStore.clear());
    return had;
  }

  /// Drops the queue, as every read does, when the app is now signed in as
  /// someone else, and tells listeners. The player calls it the moment the
  /// sign-in changes, rather than waiting for the next read.
  void checkSignIn() {
    if (_checkOwner()) notifyListeners();
  }

  void _reset() {
    _context = const [];
    _order = const [];
    _position = 0;
    _queued.clear();
    _current = null;
    _fromQueue = false;
    _shuffle = false;
    _repeat = MusicRepeatMode.off;
  }

  /// A hash of [owner], which the saved queue is tagged with.
  static String _tag(String owner) =>
      sha256.convert(utf8.encode(owner)).toString();

  /// Reads back the queue saved under the account the app is signed in as,
  /// when nothing has been played yet. A queue saved under another sign-in
  /// is deleted.
  Future<void> restore() async {
    if (!_persist) return;
    final saved = await PlayQueueStore.load();
    _checkOwner();
    final tag = _tag(_owner!);
    final state = saved.state;
    final context = saved.context;
    if (state == null || state['owner'] != tag || context?['owner'] != tag) {
      if (state != null || context != null) await PlayQueueStore.clear();
      return;
    }
    if (_current != null) return;
    try {
      List<MusicTrack> tracks(Object? list) => [
        for (final json in list as List<dynamic>)
          MusicTrack.fromJson(json as Map<String, dynamic>),
      ];
      final contextTracks = tracks(context!['tracks']);
      final order = [
        for (final i in context['order'] as List<dynamic>) i as int,
      ];
      final position = state['position'] as int;
      final fromQueue = state['fromQueue'] == true;
      if (order.any((i) => i < 0 || i >= contextTracks.length) ||
          (order.isNotEmpty && (position < 0 || position >= order.length))) {
        throw const FormatException('play queue out of range');
      }
      final current = fromQueue || order.isEmpty
          ? state['current'] == null
                ? null
                : MusicTrack.fromJson(state['current'] as Map<String, dynamic>)
          : contextTracks[order[position]];
      _context = List.unmodifiable(contextTracks);
      _order = order;
      _position = position;
      _queued
        ..clear()
        ..addAll(tracks(state['queued']));
      _current = current;
      _fromQueue = fromQueue;
      _shuffle = state['shuffle'] == true;
      _repeat =
          MusicRepeatMode.values.asNameMap()[state['repeat']] ??
          MusicRepeatMode.off;
    } on Object catch (e) {
      debugPrint('[play_queue_controller.dart] unreadable saved queue: $e');
      _reset();
      await PlayQueueStore.clear();
      return;
    }
    notifyListeners();
  }

  /// Tells listeners the queue changed, and saves it: its [context] too when
  /// that changed.
  void _changed({bool context = false}) {
    notifyListeners();
    if (!_persist) return;
    final tag = _tag(_owner!);
    unawaited(
      PlayQueueStore.save(
        {
          'owner': tag,
          'position': _position,
          'fromQueue': _fromQueue,
          'current': _current?.toJson(),
          'queued': [for (final track in _queued) track.toJson()],
          'shuffle': _shuffle,
          'repeat': _repeat.name,
        },
        context: context
            ? {
                'owner': tag,
                'tracks': [for (final track in _context) track.toJson()],
                'order': _order,
              }
            : null,
      ),
    );
  }

  /// Empties the queue: nothing plays, nothing is queued, and the saved
  /// copy is deleted. Shuffle and repeat stay as they are.
  void clear() {
    _checkOwner();
    final shuffle = _shuffle;
    final repeat = _repeat;
    _reset();
    _shuffle = shuffle;
    _repeat = repeat;
    _changed(context: true);
  }

  /// The track playing, or null before anything has.
  MusicTrack? get current {
    _checkOwner();
    return _current;
  }

  /// Whether the context plays in shuffled order.
  bool get shuffle {
    _checkOwner();
    return _shuffle;
  }

  /// What happens at the end of a track.
  MusicRepeatMode get repeat {
    _checkOwner();
    return _repeat;
  }

  /// The tracks queued by hand, in the order they will play.
  List<MusicTrack> get queued {
    _checkOwner();
    return List.unmodifiable(_queued);
  }

  /// Up to [limit] context tracks still to play after [queued], in play
  /// order. With repeat all it wraps round to the start of the context.
  List<MusicTrack> upcoming({int limit = upcomingLimit}) {
    _checkOwner();
    final rest = _order.skip(_position + 1);
    final wrapped = _repeat == MusicRepeatMode.all
        ? rest.followedBy(_order.take(_position + (_fromQueue ? 1 : 0)))
        : rest;
    return [for (final i in wrapped.take(limit)) _context[i]];
  }

  /// The track `next(ended: true)` would return, without moving to it: what
  /// plays when [current] ends by itself, null when nothing does. The music
  /// player queues it in its engine, to play without a gap (#4804).
  MusicTrack? get upNext {
    _checkOwner();
    if (_repeat == MusicRepeatMode.one) return _current;
    if (_queued.isNotEmpty) return _queued.first;
    if (_position + 1 < _order.length) return _context[_order[_position + 1]];
    return _repeat == MusicRepeatMode.all && _order.isNotEmpty
        ? _context[_order.first]
        : null;
  }

  /// Whether [next] has a track to move to.
  bool get hasNext {
    _checkOwner();
    return _queued.isNotEmpty ||
        _position + 1 < _order.length ||
        (_repeat == MusicRepeatMode.all && _order.isNotEmpty);
  }

  /// Whether [current] is playing as part of its album (#4765): a context
  /// track played in order, with the track before or after it from the same
  /// album. Volume leveling's automatic mode uses the album's gain then. A
  /// track queued by hand, a shuffle, or an album's lone track is not.
  bool get playingAlbum {
    _checkOwner();
    final album = _current?.albumKey ?? '';
    if (album.isEmpty || _fromQueue || _shuffle) return false;
    bool sameAlbum(int position) =>
        position >= 0 &&
        position < _order.length &&
        _context[_order[position]].albumKey == album;
    return sameAlbum(_position - 1) || sameAlbum(_position + 1);
  }

  /// Whether [current] is the file at [relPath] on drive [serial] (empty for
  /// the internal one).
  bool isCurrent(String relPath, String serial) {
    final track = current;
    return track != null && track.relPath == relPath && track.serial == serial;
  }

  /// Points every place the file at [relPath] on drive [serial] sits in
  /// the queue (playing, in the context, queued by hand) at [newRelPath],
  /// where it has been renamed to (#4930), so it plays on from there.
  void renamed({
    required String serial,
    required String relPath,
    required String newRelPath,
  }) {
    _checkOwner();
    MusicTrack follow(MusicTrack track) =>
        track.relPath == relPath && track.serial == serial
        ? track.movedTo(newRelPath)
        : track;
    _context = List.unmodifiable(_context.map(follow));
    _queued.setAll(0, _queued.map(follow).toList());
    final current = _current;
    if (current != null) _current = follow(current);
    _changed(context: true);
  }

  /// Plays [tracks] from [track]: they become the context, in order or,
  /// with [shuffle] on, shuffled with [track] first. A [track] that is not
  /// among them plays alone. The tracks queued by hand stay queued.
  void playFrom(List<MusicTrack> tracks, MusicTrack track) {
    _checkOwner();
    final index = tracks.indexOf(track);
    _context = List.unmodifiable(index < 0 ? [track] : tracks);
    final start = index < 0 ? 0 : index;
    _order = _shuffle
        ? _shuffledFrom(start)
        : List.generate(_context.length, (i) => i);
    _position = _shuffle ? 0 : start;
    _current = track;
    _fromQueue = false;
    _changed(context: true);
  }

  /// Plays [track] alone, such as an audio file opened from Files.
  void playOne(MusicTrack track) => playFrom(const [], track);

  /// Plays [tracks] strictly in order from [startAt], turning shuffle off and
  /// clearing hand-queued tracks, as an audiobook's chapters play (#4932).
  void playOrdered(List<MusicTrack> tracks, {int startAt = 0}) {
    _checkOwner();
    if (tracks.isEmpty) return;
    final index = startAt.clamp(0, tracks.length - 1);
    _shuffle = false;
    _queued.clear();
    _context = List.unmodifiable(tracks);
    _order = List.generate(_context.length, (i) => i);
    _position = index;
    _current = _context[index];
    _fromQueue = false;
    _changed(context: true);
  }

  /// Jumps directly to context track [index] in deterministic order and
  /// returns it, or null when [index] is out of range.
  MusicTrack? jumpToContext(int index) {
    _checkOwner();
    if (index < 0 || index >= _context.length) return null;
    _shuffle = false;
    _order = List.generate(_context.length, (i) => i);
    _position = index;
    _current = _context[index];
    _fromQueue = false;
    _changed(context: true);
    return _current;
  }

  /// Moves on to the next track and returns it: the first queued, else the
  /// context's next, else, with repeat all, the context's first. Null at
  /// the end of a queue that does not repeat, which leaves [current] as it
  /// is. When the track [ended] by itself and repeat is one, it is the same
  /// track again; pressing next skips it whatever the repeat.
  MusicTrack? next({bool ended = false}) {
    _checkOwner();
    if (ended && _repeat == MusicRepeatMode.one) return _current;
    if (_queued.isNotEmpty) {
      _current = _queued.removeAt(0);
      _fromQueue = true;
      _changed();
      return _current;
    }
    if (_order.isEmpty) return null;
    if (_position + 1 < _order.length) {
      _position++;
    } else if (_repeat == MusicRepeatMode.all) {
      _position = 0;
    } else {
      return null;
    }
    return _playContextPosition();
  }

  /// Goes back a track and returns it: from a queued track to the context
  /// track before it, else to the context's previous, else, with repeat
  /// all, to its last. Null at the start, which leaves [current] as it is.
  MusicTrack? previous() {
    _checkOwner();
    if (_order.isEmpty) return null;
    // The context track before a queued one is the one at _position.
    if (!_fromQueue) {
      if (_position > 0) {
        _position--;
      } else if (_repeat == MusicRepeatMode.all && _order.length > 1) {
        _position = _order.length - 1;
      } else {
        return null;
      }
    }
    return _playContextPosition();
  }

  MusicTrack _playContextPosition() {
    _current = _context[_order[_position]];
    _fromQueue = false;
    _changed();
    return _current!;
  }

  /// Turns shuffle on or off. On, the rest of the context is shuffled after
  /// the context track playing; off, it goes back to its own order from
  /// that track.
  void toggleShuffle() {
    _checkOwner();
    _shuffle = !_shuffle;
    if (_order.isNotEmpty) {
      final at = _order[_position];
      _order = _shuffle
          ? _shuffledFrom(at)
          : List.generate(_context.length, (i) => i);
      _position = _shuffle ? 0 : at;
    }
    _changed(context: true);
  }

  /// Moves [repeat] on: off, all, one, off.
  void cycleRepeat() {
    _checkOwner();
    _repeat = _repeat.next;
    _changed();
  }

  /// Queues [track] to play straight after the one playing.
  void playNext(MusicTrack track) {
    _checkOwner();
    _queued.insert(0, track);
    _changed();
  }

  /// Queues [track] after everything already queued by hand.
  void addToQueue(MusicTrack track) {
    _checkOwner();
    _queued.add(track);
    _changed();
  }

  /// Takes the track at [index] in [queued] out of the queue.
  void removeQueued(int index) {
    _checkOwner();
    if (index < 0 || index >= _queued.length) return;
    _queued.removeAt(index);
    _changed();
  }

  /// Empties [queued]. The context plays on.
  void clearQueue() {
    _checkOwner();
    _queued.clear();
    _changed();
  }

  /// The context's indexes, [first] first and the rest shuffled.
  List<int> _shuffledFrom(int first) => [
    first,
    ...[
      for (var i = 0; i < _context.length; i++)
        if (i != first) i,
    ]..shuffle(_random),
  ];
}
