import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/app_settings.dart';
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
/// The queue lives on this device, in memory, as the player's own state
/// always has: nothing about it goes to the Quark but the track playing,
/// which the player reports (#4720). It belongs to one account. Every read
/// and change first checks the Quark and the session it was made under, and
/// a queue made under another sign-in is dropped, shuffle and repeat with
/// it, so one person's queue never plays for the next.
class PlayQueueController extends ChangeNotifier {
  /// Creates an empty queue. [owner] names the account the app is signed in
  /// as, and [random] shuffles; a test passes its own of each.
  PlayQueueController({String Function()? owner, Random? random})
    : _ownerOf = owner ?? _signedIn,
      _random = random ?? Random();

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

  /// Drops everything when the app is now signed in as someone else.
  void _checkOwner() {
    final owner = _ownerOf();
    if (owner == _owner) return;
    _owner = owner;
    _context = const [];
    _order = const [];
    _position = 0;
    _queued.clear();
    _current = null;
    _fromQueue = false;
    _shuffle = false;
    _repeat = MusicRepeatMode.off;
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

  /// Whether [next] has a track to move to.
  bool get hasNext {
    _checkOwner();
    return _queued.isNotEmpty ||
        _position + 1 < _order.length ||
        (_repeat == MusicRepeatMode.all && _order.isNotEmpty);
  }

  /// Whether [current] is the file at [relPath] on drive [serial] (empty for
  /// the internal one).
  bool isCurrent(String relPath, String serial) {
    final track = current;
    return track != null && track.relPath == relPath && track.serial == serial;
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
    notifyListeners();
  }

  /// Plays [track] alone, such as an audio file opened from Files.
  void playOne(MusicTrack track) => playFrom(const [], track);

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
      notifyListeners();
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
    notifyListeners();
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
    notifyListeners();
  }

  /// Moves [repeat] on: off, all, one, off.
  void cycleRepeat() {
    _checkOwner();
    _repeat = _repeat.next;
    notifyListeners();
  }

  /// Queues [track] to play straight after the one playing.
  void playNext(MusicTrack track) {
    _checkOwner();
    _queued.insert(0, track);
    notifyListeners();
  }

  /// Queues [track] after everything already queued by hand.
  void addToQueue(MusicTrack track) {
    _checkOwner();
    _queued.add(track);
    notifyListeners();
  }

  /// Takes the track at [index] in [queued] out of the queue.
  void removeQueued(int index) {
    _checkOwner();
    if (index < 0 || index >= _queued.length) return;
    _queued.removeAt(index);
    notifyListeners();
  }

  /// Empties [queued]. The context plays on.
  void clearQueue() {
    _checkOwner();
    _queued.clear();
    notifyListeners();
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
