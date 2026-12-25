import 'package:quark/models/media_session_item.dart';

/// What changed since the last report a [MediaSessionReporter] took.
class MediaSessionChange {
  /// One report's changes.
  const MediaSessionChange({
    required this.track,
    required this.playing,
    required this.duration,
    required this.skips,
    required this.moved,
  });

  /// Nothing to tell the system.
  static const none = MediaSessionChange(
    track: false,
    playing: false,
    duration: false,
    skips: false,
    moved: false,
  );

  /// Another item is loaded, or the loaded one's details changed.
  final bool track;

  /// Play or pause changed.
  final bool playing;

  /// The track's length changed, from unknown to known for one.
  final bool duration;

  /// The seek-back and seek-forward controls came or went.
  final bool skips;

  /// The system's idea of the position is out of date: the track, play or
  /// pause, the length or the speed changed, or the position jumped.
  final bool moved;

  /// Whether there is anything to tell the system.
  bool get any => track || playing || duration || skips || moved;
}

/// Picks out, from the player's reports, what a system media session has to
/// hear about (#4768, #4802).
///
/// The player reports on every engine tick, many times a second. A system
/// session moves its position on by itself while playing, so it only needs a
/// position when it would otherwise show the wrong one: when the track, play
/// or pause, the length or the speed changes, or the position jumps by more
/// than [drift] from where it should be by now, which is a seek.
class MediaSessionReporter {
  /// Measures time with [now], the wall clock by default.
  MediaSessionReporter({DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// A jump bigger than this, from where the position should be by now, is a
  /// seek the system has to be told about.
  static const drift = Duration(milliseconds: 1500);

  final DateTime Function() _now;

  MediaSessionItem? _item;
  bool? _playing;
  double _speed = 1;
  bool? _skips;
  Duration? _duration;
  Duration _position = Duration.zero;
  DateTime _positionAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Takes one report and says what changed since the one before.
  MediaSessionChange take({
    required MediaSessionItem item,
    required bool playing,
    required Duration position,
    required Duration duration,
    required double speed,
    required bool skips,
  }) {
    final now = _now();
    final trackChanged = item != _item;
    final playingChanged = playing != _playing;
    final durationChanged = duration != _duration;
    final skipsChanged = skips != _skips;
    final speedChanged = speed != _speed;
    final expected = (_playing ?? false)
        ? _position + now.difference(_positionAt) * _speed
        : _position;
    final moved =
        trackChanged ||
        playingChanged ||
        durationChanged ||
        speedChanged ||
        (position - expected).abs() > drift;
    _item = item;
    _playing = playing;
    _duration = duration;
    _skips = skips;
    _speed = speed;
    if (moved) {
      _position = position;
      _positionAt = now;
    }
    return MediaSessionChange(
      track: trackChanged,
      playing: playingChanged,
      duration: durationChanged,
      skips: skipsChanged,
      moved: moved,
    );
  }

  /// Forgets every report, so the next one is all news.
  void reset() {
    _item = null;
    _playing = null;
    _duration = null;
    _skips = null;
    _speed = 1;
    _position = Duration.zero;
  }
}
