// cspell:ignore nexttrack previoustrack seekto seekbackward seekforward
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:quark/models/music_track.dart';
import 'package:quark/services/media_session.dart';
import 'package:web/web.dart' as web;

/// The web's [MediaSession]: the browser's Media Session API, or nothing in
/// a browser without one.
MediaSession createMediaSession() => BrowserMediaSession();

/// The `seekTime` the browser passes with a `seekto` action, in seconds.
extension type SeekActionDetails(JSObject _) implements JSObject {
  /// Where to seek to, in seconds.
  external double? get seekTime;
}

/// A [MediaSession] over `navigator.mediaSession`, which hands the browser
/// the track for its media hub and the OS's now-playing controls, and takes
/// back hardware media keys and those controls' presses.
///
/// The player reports on every tick, so this writes to the browser only what
/// changed: the metadata when the track does, the playback state when play
/// or pause does, and the position when it jumps from where the browser
/// would put it on its own.
class BrowserMediaSession implements MediaSession {
  /// A jump bigger than this, from where the position should be by now, is a
  /// seek the browser has to be told about.
  static const _drift = Duration(milliseconds: 1500);

  web.MediaSession? get _session => web.window.navigator.has('mediaSession')
      ? web.window.navigator.mediaSession
      : null;

  MusicTrack? _track;
  bool? _playing;
  double _speed = 1;
  bool? _skips;
  MediaSessionActions? _actions;
  Duration? _duration;
  Duration _position = Duration.zero;
  DateTime _positionAt = DateTime.now();

  /// Sets [action]'s handler, or clears it when [handler] is null, so the
  /// browser stops offering the control.
  void _handle(String action, void Function(JSObject? details)? handler) {
    try {
      _session?.setActionHandler(action, handler?.toJS);
    } catch (_) {
      // A browser that does not know an action throws rather than ignore it.
    }
  }

  @override
  void bind(MediaSessionActions actions) {
    _actions = actions;
    _handle('play', (_) => actions.play());
    _handle('pause', (_) => actions.pause());
    _handle('nexttrack', (_) => actions.next());
    _handle('previoustrack', (_) => actions.previous());
    _handle('seekto', (details) {
      final seconds = details == null
          ? null
          : SeekActionDetails(details).seekTime;
      if (seconds == null) return;
      actions.seekTo(Duration(milliseconds: (seconds * 1000).round()));
    });
  }

  @override
  void update({
    required MusicTrack track,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) {
    final session = _session;
    if (session == null) return;
    final actions = _actions;
    if (skips != _skips && actions != null) {
      _skips = skips;
      _handle('seekbackward', skips ? (_) => actions.seekBackward() : null);
      _handle('seekforward', skips ? (_) => actions.seekForward() : null);
    }
    final now = DateTime.now();
    var moved = false;
    if (!identical(track, _track)) {
      _track = track;
      session.metadata = web.MediaMetadata(
        web.MediaMetadataInit(
          title: track.title,
          artist: track.artist,
          album: track.album,
        ),
      );
      moved = true;
    }
    if (playing != _playing) {
      _playing = playing;
      session.playbackState = playing ? 'playing' : 'paused';
      moved = true;
    }
    if (duration != _duration) {
      _duration = duration;
      moved = true;
    }
    if (speed != _speed) {
      _speed = speed;
      moved = true;
    }
    final expected = playing
        ? _position + now.difference(_positionAt) * speed
        : _position;
    if ((position - expected).abs() > _drift) moved = true;
    if (!moved) return;
    _position = position;
    _positionAt = now;
    if (duration <= Duration.zero) return;
    try {
      session.setPositionState(
        web.MediaPositionState(
          duration: duration.inMilliseconds / 1000,
          playbackRate: speed,
          position:
              (position > duration ? duration : position).inMilliseconds / 1000,
        ),
      );
    } catch (_) {
      // A browser that rejects the state keeps showing the one before.
    }
  }

  @override
  void clear() {
    final session = _session;
    _track = null;
    _playing = null;
    _duration = null;
    _speed = 1;
    if (_skips ?? false) {
      _handle('seekbackward', null);
      _handle('seekforward', null);
    }
    _skips = null;
    if (session == null) return;
    session.metadata = null;
    session.playbackState = 'none';
  }
}
